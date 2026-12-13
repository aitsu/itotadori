#!/usr/bin/env python3
"""Compare completed CLI scans on an identical mock catalog. No network or token required."""
import argparse
import csv
import hashlib
import platform
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

MOCK = Path(__file__).resolve().parent
CASES = {
    # api, cache state, request limit, view, additional options
    "baseline": ("graphql", "off", 1, "all", []),
    "cold": ("graphql", "cold", 1, "all", []),
    "warm": ("graphql", "warm", 1, "all", []),
    **{"parallel-%d" % n: ("graphql", "off", n, "all", []) for n in (2, 4, 8)},
    "rest": ("rest", "off", 1, "all", []),
    "rest-4": ("rest", "off", 4, "all", []),
    "auto-warm": ("auto", "warm", 4, "all", []),
    "branches": ("graphql", "off", 1, "branches", []),
    "stages": ("graphql", "off", 1, "stages", []),
    "multi-package": ("graphql", "off", 1, "all", ["--package", "drupal/token"]),
    "info": ("graphql", "off", 1, "all", ["--with-project-info"]),
    "csv": ("graphql", "off", 1, "all", ["--with-csv"]),
    "info-csv": ("graphql", "off", 1, "all", ["--with-project-info", "--with-csv"]),
}


def config(directory, count):
    stages = {name.upper(): {"source_branch": branch, "job": "deploy-" + name}
              for name, branch in (("test", "test"), ("ref", "ref"), ("prod", "ref"))}
    projects = {"Example (Site %02d)" % i: {"path": "bench/site-%02d" % i} for i in range(1, count + 1)}
    exceptions = {key: {"profile": "external"} for i, key in enumerate(projects, 1) if i % 4 == 0}
    (directory / "projects.json").write_text(json.dumps({"projects": projects}))
    (directory / "builders.json").write_text(json.dumps({
        "stages": stages, "profiles": {"external": {"stages": {"TEST": stages["TEST"]}}},
        "projects": exceptions}))


def git_oid(kind, data):
    return hashlib.sha1(kind + b" %d\0" % len(data) + data).digest()


def unique_locks(directory, count, libraries):
    # Build distinct content and real Git commit IDs from the corresponding
    # trees. Revisions 1 and 2 still share a blob, and main and ci share a head.
    catalog = {}
    identity = b"Benchmark <fixture@example.invalid> 1700000000 +0000"
    common = [{"name": "example/lib-%d" % i, "version": "1.0", "type": "library"} for i in range(libraries)]
    for site in range(1, count + 1):
        path = "bench/site-%02d" % site
        folder = directory / "objects" / str(site)
        folder.mkdir(parents=True)
        commits = []
        for revision, version in enumerate(("6.3.2", "6.3.2", "6.3.3", "6.3.1"), 1):
            packages = [{"name": "drupal/webform", "type": "drupal-module", "version": version}, *common,
                        {"name": "example/site-%02d" % site, "type": "library", "version": "1.0"}]
            data = json.dumps({"packages": packages, "packages-dev": [
                {"name": "drupal/token", "type": "drupal-module", "version": "1.0"}]},
                separators=(",", ":")).encode()
            (folder / version).write_bytes(data)
            tree = git_oid(b"tree", b"100644 composer.lock\0" + git_oid(b"blob", data))
            body = (b"tree " + tree.hex().encode() + b"\nauthor " + identity + b"\ncommitter " + identity
                    + b"\n\nFixture revision %d\n" % revision)
            commits.append(git_oid(b"commit", body).hex())
        (folder / "commits.json").write_text(json.dumps(commits))
        catalog[path] = commits
    return catalog


def run_case(root, directory, count, delay, libraries, case, unique):
    api, cache, workers, view, flags = CASES[case]
    env = {"PATH": str(MOCK) + ":" + os.environ["PATH"], "HOME": str(directory), "LC_ALL": "C",
           "GITLAB_PROJECTS": str(directory / "projects.json"), "GITLAB_TOKEN": "fixture",
           "GITLAB_URL": "https://benchmark.invalid", "ITOTADORI_LANG": "en",
           "ITOTADORI_BUILDERS_FILE": str(directory / "builders.json"),
           "ITOTADORI_CACHE_DIR": str(directory / ("cache-" + case)),
           "ITOTADORI_API_MODE": api, "ITOTADORI_API_CONCURRENCY": str(workers),
           "ITOTADORI_CACHE": "false" if cache == "off" else "true",
           "BENCH_LIBRARIES": str(libraries), "BENCH_DELAY_MS": str(delay), "BENCH_LOG": str(directory / "requests")}
    if unique is not None:
        env["BENCH_PROJECT_OBJECTS"] = str(directory / "objects")
    cmd = [str(root / "bin/itotadori"), "scan", "--package", "drupal/webform", "--format", "json",
           "--include-missing", "--view", view] + flags
    log = Path(env["BENCH_LOG"])
    for _ in range(2 if cache == "warm" else 1):
        log.write_text("")
        start = time.monotonic()
        result = subprocess.run(cmd, env=env, cwd=directory, capture_output=True)
        wall = time.monotonic() - start
        if result.returncode:
            raise RuntimeError(result.stderr.decode())
    rows = json.loads(result.stdout)
    expected = 0 if view == "stages" else count * 4
    if view != "branches":
        expected += count * 3 - 2 * (count // 4)
    if "--package" in flags:
        expected *= 2
    assert len(rows) == expected and all(row["status"] == "ok" for row in rows), (case, rows[:3])
    revisions = {"main": 1, "ci": 1, "test": 2, "ref": 3, "TEST": 2, "REF": 3, "PROD": 4}
    versions = {1: "6.3.2", 2: "6.3.2", 3: "6.3.3", 4: "6.3.1"}
    for row in rows:
        revision = revisions[row["name"]]
        expected_sha = "%040x" % revision if unique is None else unique[row["source"]][revision - 1]
        assert row["sha"] == expected_sha, (case, row)
        if row["package"] == "drupal/token":
            assert row["composer_section"] == "packages-dev" and row["version"] == "1.0", (case, row)
        else:
            assert row["package"] == "drupal/webform" and row["composer_section"] == "packages", (case, row)
            assert row["version"] == versions[revision], (case, row)
    if "--with-csv" in flags:
        with (directory / "itotadori.csv").open(encoding="utf-8-sig") as src:
            assert len(list(csv.reader(src, delimiter=";"))) == len(rows) + 1
    # Compare data independently of display-only metadata, API and concurrency level.
    digest = hashlib.sha256(json.dumps([[r[k] for k in ("source", "kind", "name", "branch", "package", "version", "sha")]
                                        for r in rows], separators=(",", ":")).encode()).hexdigest()[:16]
    calls = [line.split() for line in log.read_text().splitlines()]
    events = sorted((float(t), change) for _, a, b, _, _ in calls for t, change in [(a, 1), (b, -1)])
    active = peak = 0
    for _, delta in events:
        active += delta
        peak = max(active, peak)
    return [case, count, delay, "%.3f" % wall, len(calls), sum(int(c[3]) for c in calls),
            sum(int(c[4]) for c in calls), peak, len(rows), digest]


def local_lookup(root, directory, libraries):
    # Measure a complete offline invocation on an already available lockfile.
    packages = [{"name": "example/lib-%d" % i, "version": "1.0", "type": "library"}
                for i in range(libraries)]
    packages.append({"name": "drupal/webform", "version": "6.3.2", "type": "drupal-module"})
    (directory / "composer.lock").write_text(json.dumps({"packages": packages, "packages-dev": []}))
    start = time.monotonic()
    output = subprocess.run([str(root / "bin/itotadori"), "scan", "--file", "composer.lock",
                             "--format", "json", "--package", "drupal/webform"],
                            cwd=directory, env={"PATH": str(MOCK) + ":" + os.environ["PATH"],
                                                "HOME": str(directory), "LC_ALL": "C"},
                            capture_output=True, check=True)
    wall = time.monotonic() - start
    rows = json.loads(output.stdout)
    assert len(rows) == 1 and rows[0]["version"] == "6.3.2"
    return ["local", 1, 0, "%.3f" % wall, 0, 0, 0, 0, 1, hashlib.sha256(output.stdout).hexdigest()[:16]]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkout", type=Path, default=MOCK.parents[1])
    parser.add_argument("--projects", type=int, default=24)
    parser.add_argument("--libraries", type=int, default=64, help="Additional synthetic library packages per lockfile")
    parser.add_argument("--unique-project-locks", action="store_true",
                        help="Use project-specific lockfiles and Git commit IDs, preserving reuse within a project")
    parser.add_argument("--latency-ms", type=int, default=100)
    parser.add_argument("cases", nargs="*", help="Case names: " + ", ".join([*CASES, "local"]))
    args = parser.parse_args()
    if args.libraries < 0 or args.projects < 1 or args.latency_ms < 0 or any(c not in CASES and c != "local" for c in args.cases):
        parser.error("Choose a positive project count, non-negative latency and listed case names.")
    print("System %s %s, Python %s, jq %s" % (
        platform.system(), platform.machine(), platform.python_version(),
        subprocess.check_output(["jq", "--version"], text=True).strip()), file=sys.stderr)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["case", "projects", "latency_ms", "wall_s", "requests", "down_B", "up_B", "peak", "rows", "digest"])
    with tempfile.TemporaryDirectory() as tmp:
        directory = Path(tmp)
        root = directory / "tool"
        for name in ("bin", "lib"):
            shutil.copytree(args.checkout / name, root / name)
        shutil.copyfile(args.checkout / "VERSION", root / "VERSION")
        config(directory, args.projects)
        unique = unique_locks(directory, args.projects, args.libraries) if args.unique_project_locks else None
        for case in args.cases or CASES:
            if case == "local":
                writer.writerow(local_lookup(root, directory, args.libraries))
            else:
                writer.writerow(run_case(root, directory, args.projects, args.latency_ms, args.libraries, case, unique))
            sys.stdout.flush()


if __name__ == "__main__":
    main()
