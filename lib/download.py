"""Private on-disk input for the REST readers. Invoked only in snapshot mode."""
import contextlib
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import sys
import tempfile
import uuid
from urllib.parse import parse_qs, quote, unquote, urlsplit

# Each worker stages its request records in the same transaction database.
# Readers pin one generation. Publication switches a single pointer after success.
def atomic(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        try:
            out.write(data)
            out.close()
            os.replace(out.name, path)
        finally:
            if os.path.exists(out.name):
                os.unlink(out.name)


def checked_path(text):
    if any(p in {"", ".", ".."} for p in text.split("/")) or "\0" in text:
        raise ValueError(f"invalid relative path: {text!r}")
    return text


def local(relative):
    dest = base / checked_path(relative)
    if dest.resolve() != dest:
        raise ValueError(f"unsafe snapshot path: {dest}")
    return dest


def repository_file(root, relative):
    # macOS volumes can fold case or Unicode names. Never overwrite another
    # tracked path when the local filesystem cannot represent both spellings.
    dest = root
    for part in checked_path(relative).split("/"):
        parent, dest = dest, dest / part
        if dest.exists() and part not in os.listdir(parent):
            raise ValueError(f"repository path collides on this filesystem: {relative!r}")
    return dest


def current_generation(pointer):
    current = pointer.parent
    if not current.is_symlink():
        if current.exists():
            raise ValueError(f"invalid snapshot pointer: {current}")
        return None
    target = os.readlink(current)
    if not re.fullmatch(r"capture-[a-zA-Z0-9_-]+", target):
        raise ValueError(f"invalid snapshot target: {current}")
    generation = current.parent / target
    if generation.resolve() != generation:
        raise ValueError(f"unsafe snapshot generation: {generation}")
    state = json.loads(pointer.read_text())
    if state["generation"] != target or state["database"] != "inputs.sqlite":
        raise ValueError(f"inconsistent snapshot: {pointer}")
    return state


def start(mode, url, action, cache_dir):
    parsed = urlsplit(url)
    instance = quote(parsed.netloc + parsed.path.rstrip("/"), safe=".-_")
    if instance in {"", ".", ".."}:
        raise ValueError("invalid instance")
    location = Path(cache_dir).resolve() / "downloads" / instance
    location.mkdir(mode=0o700, parents=True, exist_ok=True)
    if (location.resolve() != location or location.stat().st_uid != os.getuid()
            or location.stat().st_mode & 0o077):
        raise ValueError(f"expected a private directory: {location}")
    section = "search" if action in ("find", "grep") else "scan"
    section_dir = location / ".snapshots" / section
    pointer = section_dir / "current" / "stand.json"
    if section_dir.resolve() != section_dir:
        raise ValueError(f"unsafe snapshot directory: {section_dir}")
    section_dir.mkdir(parents=True, exist_ok=True)
    with (section_dir.parent / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_SH)
        old = current_generation(pointer)
        if old:
            # Pin the database across concurrent refreshes, even if TMPDIR
            # and the persistent cache reside on different filesystems.
            src = pointer.parent / old["database"]
            try:
                os.link(src, run / "previous.sqlite")
            except OSError:
                shutil.copyfile(src, run / "previous.sqlite")
    offline = bool(old and mode == "--download")
    state = dict(base=str(location), pointer=str(pointer), previous=old, offline=offline)
    (run / "download.json").write_text(json.dumps(state))
    if not offline:
        with sqlite3.connect(run / "download.sqlite") as db:
            db.execute("CREATE TABLE responses (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
            db.execute("CREATE TABLE locks (project TEXT, oid TEXT, value TEXT NOT NULL, PRIMARY KEY(project,oid))")
            db.execute("CREATE TABLE projects (id INTEGER PRIMARY KEY, path TEXT NOT NULL)")
    print("offline" if offline else "capture")
    print(f"{pointer} ({old['captured']})" if offline else str(location), file=sys.stderr)


def project_for(db, url):
    match = re.search(r"/projects/([0-9]+)/repository/", url)
    if not match:
        return None
    row = db.execute("SELECT path FROM projects WHERE id=?", (match[1],)).fetchone()
    if not row:
        raise ValueError(f"unknown project for {url}")
    return row[0]


def metadata(value):
    fields = {"id", "iid", "path_with_namespace", "empty_repo", "name", "path", "type",
              "commit", "sha", "ref", "tag", "status", "pipeline", "deployable", "environment",
              "created_at", "started_at", "finished_at"}
    if isinstance(value, dict):
        return {k: metadata(v) for k, v in value.items() if k in fields}
    if isinstance(value, list):
        return [metadata(item) for item in value]
    return value


def save(db, key, url, status, work, sha, path_json, expected_oid):
    body = (work / "body").read_bytes()
    headers = []
    for line in (work / "headers").read_bytes().splitlines():
        if line.lower().startswith(b"link:") and b'rel="next"' in line:
            headers.append('Link: <>; rel="next"')
        if line.partition(b":")[0].lower() in (b"x-next-page", b"x-gitlab-size", b"x-gitlab-blob-id"):
            headers.append(line.decode("latin1"))
    record = dict(status=status, headers=headers)
    raw_lock = "/files/composer.lock/raw?" in url
    raw_blob = "/repository/blobs/" in url and url.endswith("/raw")
    if status == "200" and (raw_lock or raw_blob):
        if raw_lock:
            sha = parse_qs(urlsplit(url).query)["ref"][0]
        if not re.fullmatch(r"[a-fA-F0-9]{40}(?:[a-fA-F0-9]{24})?", sha):
            raise ValueError(f"invalid commit: {sha}")
        project = checked_path(project_for(db, url))
        path = "composer.lock" if raw_lock else checked_path(json.loads(path_json))
        record["file"] = f"{project}/commits/{sha}/dateien/{path}"
        record["digest"] = hashlib.sha256(body).hexdigest()
        if raw_lock:
            digest = hashlib.sha1 if len(sha) == 40 else hashlib.sha256
            oid = digest(b"blob " + str(len(body)).encode() + b"\0" + body).hexdigest()
            if expected_oid and oid != expected_oid:
                raise ValueError(f"{project}: composer.lock does not match Git blob {expected_oid}")
            db.execute("INSERT OR REPLACE INTO locks VALUES (?,?,?)", (project, oid, json.dumps(record)))
        atomic(repository_file(run / "files", record["file"]), body)
    elif key.startswith("HEAD "):
        record["body"] = ""
    else:
        record["body"] = json.dumps(metadata(json.loads(body))) if status == "200" else ""
        if status == "200" and ("/groups/" in url or re.search(r"/projects/[^/?]+$", url)):
            details = json.loads(body)
            for item in details if isinstance(details, list) else [details]:
                if not isinstance(item, dict) or "id" not in item:
                    continue
                project = (item.get("path_with_namespace") if isinstance(details, list)
                           else unquote(url.rsplit("/", 1)[1]))
                if project:
                    db.execute("INSERT OR REPLACE INTO projects VALUES (?,?)",
                               (item["id"], checked_path(project)))
    db.execute("INSERT OR REPLACE INTO responses VALUES (?,?)", (key, json.dumps(record)))


def previous():
    old = settings["previous"]
    if old:
        # Open read-only, including on an incomplete or damaged disk.
        return sqlite3.connect((run / "previous.sqlite").as_uri() + "?mode=ro", uri=True)
    return None


def immutable(key):
    return bool(re.search(r"/repository/(blobs/[a-f0-9]{40,64}/raw$|(?:files/[^?]+|tree)\?ref=[a-fA-F0-9]{40}(?:[a-fA-F0-9]{24})?(?:&|$))", key))


def subtree(db, key):
    """Serve narrower directory queries from completely captured recursive pages."""
    if "/repository/tree?" not in key:
        return None
    endpoint, query = key.split("?", 1)
    args = parse_qs(query)
    if args.get("recursive") != ["true"] or not args.get("path"):
        return None
    directory = args["path"][0]
    parent = directory
    while parent:
        parent = parent.rpartition("/")[0]
        suffix = "&path=" + quote(parent, safe="") if parent else ""
        prefix = f"{endpoint}?ref={args['ref'][0]}&recursive=true{suffix}&per_page=100&page="
        files = []
        page = 1
        while True:
            row = db.execute("SELECT value FROM responses WHERE key=?", (prefix + str(page),)).fetchone()
            if not row:
                break
            record = json.loads(row[0])
            if record["status"] != "200":
                break
            rows = json.loads(record["body"])
            files.extend(r for r in rows if r["path"].startswith(directory + "/"))
            headers = dict(h.lower().split(":", 1) for h in record["headers"])
            next_page = headers.get("x-next-page")
            if (next_page is not None and not next_page.strip()) or (
                next_page is None and "link" not in headers and len(rows) < 100
            ):
                start = (int(args["page"][0]) - 1) * 100
                hint = str(start // 100 + 2) if start + 100 < len(files) else ""
                return {"status": "200", "headers": ["X-Next-Page: " + hint],
                        "body": json.dumps(files[start:start + 100])}
            page += 1
    return None


def lookup(key, work, reuse, oid=None):
    # Refresh must recheck access to a path before it can reuse an old blob.
    if reuse and (key.startswith("HEAD ") or ("/files/composer.lock/raw?" in key and not oid)):
        return False
    if reuse and not immutable(key):
        return False
    old = previous()
    if not old:
        return False
    with contextlib.closing(old):
        if oid:
            with sqlite3.connect(run / "download.sqlite") as db:
                project = project_for(db, key)
            row = old.execute("SELECT value FROM locks WHERE project=? AND oid=?", (project, oid)).fetchone()
        else:
            row = old.execute("SELECT value FROM responses WHERE key=?", (key,)).fetchone()
        record = json.loads(row[0]) if row else subtree(old, key)
    if record is None:
        return False
    if reuse and record["status"] != "200":
        return False
    if "file" in record:
        try:
            body = local(record["file"]).read_bytes()
        except FileNotFoundError:
            if reuse:
                return False
            raise
        if hashlib.sha256(body).hexdigest() != record["digest"]:
            if reuse:
                return False
            raise ValueError(f"damaged download: {record['file']}")
    else:
        body = record["body"].encode()
    (work / "body").write_bytes(body)
    (work / "headers").write_bytes(("\r\n".join(record["headers"]) + "\r\n").encode("latin1"))
    print(record["status"])
    return True


def describe(generation, section, captured):
    """Expose the evidence in repository terms alongside the request index."""
    with sqlite3.connect(run / "download.sqlite") as db:
        projects = {str(i): p for i, p in db.execute("SELECT id,path FROM projects")}
        summaries = {p: {"project": p, "captured": captured, "branches": {}, "stages": []}
                     for p in projects.values()}
        trees = {}
        for key, value in db.execute("SELECT key,value FROM responses"):
            rec = json.loads(value)
            if rec["status"] != "200":
                continue
            url = urlsplit(key.split(" ", 1)[1])
            match = re.search(r"/projects/([0-9]+)/repository/(branches|tree)$", url.path)
            if not match:
                continue
            project = projects.get(match[1])
            if not project:
                continue
            rows = json.loads(rec["body"])
            if match[2] == "branches":
                summaries[project]["branches"].update({r["name"]: r["commit"]["id"] for r in rows})
            else:
                query = parse_qs(url.query)
                if query.get("recursive") == ["true"]:
                    sha = query["ref"][0]
                    if not re.fullmatch(r"[a-fA-F0-9]{40}(?:[a-fA-F0-9]{24})?", sha):
                        raise ValueError("invalid tree commit")
                    directory = query.get("path", [""])[0]
                    tree = trees.setdefault((project, sha), {})
                    tree.setdefault(directory, []).extend(r["path"] for r in rows if r["type"] == "blob")
        for (project, sha), tree in trees.items():
            dest = local(f"{project}/commits/{sha}/baum.json")
            prior = json.loads(dest.read_text()) if dest.exists() else {}
            prior.update({d: sorted(set(paths)) for d, paths in tree.items()})
            atomic(dest, json.dumps(prior, ensure_ascii=False, indent=2).encode())
    data = run / "data"
    if section == "scan" and data.exists():
        for line in data.read_text().splitlines():
            item = json.loads(line)
            if item.get("source") in summaries and "prod" in item:
                summaries[item["source"]]["production"] = item["prod"]
    observations = run / "observations"
    if observations.exists():
        for line in observations.read_text().splitlines():
            item = json.loads(line)
            if item.get("kind") == "stage" and item["source"] in summaries:
                summaries[item["source"]]["stages"].append({k: v for k, v in item.items() if k != "packages"})
    catalog = run / "catalog"
    if catalog.exists():
        for item in json.loads(catalog.read_text())["projects"]:
            if item["path"] in summaries:
                summaries[item["path"]]["name"] = item.get("project_key")
    for project, summary in summaries.items():
        manifest = generation / "projects" / checked_path(project) / "stand.json"
        atomic(manifest, json.dumps(summary, ensure_ascii=False, indent=2).encode())
        # A stable, project-local link follows the same atomic switch as the DB.
        project_dir = local(project)
        project_dir.mkdir(parents=True, exist_ok=True)
        link = project_dir / f"stand-{section}.json"
        target = generation.parent / "current" / manifest.relative_to(generation)
        relative = os.path.relpath(target, project_dir)
        if not link.is_symlink() or os.readlink(link) != relative:
            tmp = project_dir / (".link-" + uuid.uuid4().hex)
            tmp.symlink_to(relative)
            os.replace(tmp, link)
    return sorted(summaries)


def publish():
    pointer = Path(settings["pointer"])
    section_dir = pointer.parent.parent
    with (section_dir.parent / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        current = current_generation(pointer)
        if current != settings["previous"]:
            raise ValueError("another invocation updated this snapshot; repeat --refresh")
        if current:
            with sqlite3.connect(run / "download.sqlite") as db, contextlib.closing(previous()) as old:
                db.executemany("INSERT OR IGNORE INTO locks VALUES (?,?,?)", old.execute("SELECT * FROM locks"))
                for key, value in old.execute("SELECT key,value FROM responses"):
                    if immutable(key):
                        db.execute("INSERT OR IGNORE INTO responses VALUES (?,?)", (key, value))
        staged = run / "files"
        for file in staged.rglob("*"):
            if file.is_file():
                relative = file.relative_to(staged).as_posix()
                dest = local(relative)
                repository_file(base, relative)
                if not dest.exists() or dest.read_bytes() != file.read_bytes():
                    atomic(dest, file.read_bytes())
        generation = Path(tempfile.mkdtemp(prefix="capture-", dir=section_dir))
        old_dir = section_dir / current["generation"] if current else None
        try:
            shutil.copyfile(run / "download.sqlite", generation / "inputs.sqlite")
            captured = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")
            projects = describe(generation, section_dir.name, captured)
            manifest = dict(captured=captured, generation=generation.name, database="inputs.sqlite", projects=projects)
            atomic(generation / "stand.json", json.dumps(manifest, indent=2).encode())
            switch = section_dir / (".link-" + uuid.uuid4().hex)
            switch.symlink_to(generation.name)
            os.replace(switch, pointer.parent)
        except Exception:
            shutil.rmtree(generation)
            raise
        if old_dir:
            shutil.rmtree(old_dir)
        print(f"{pointer} ({captured})", file=sys.stderr)


def main(args):
    global run, settings, base
    run, command, *args = args
    run = Path(run)
    if command == "start":
        start(*args)
        return 0
    settings = json.loads((run / "download.json").read_text())
    base = Path(settings["base"])
    if command == "publish":
        publish()
    elif command == "alias":
        project, sha, path_json, oid, empty = args
        if not re.fullmatch(r"[a-fA-F0-9]{40}(?:[a-fA-F0-9]{24})?", sha):
            raise ValueError("invalid commit")
        path = checked_path(json.loads(path_json))
        with sqlite3.connect(run / "download.sqlite") as db:
            row = db.execute("SELECT value FROM responses WHERE key=?", (oid,)).fetchone()
        dest = repository_file(run / "files", f"{checked_path(project)}/commits/{sha}/dateien/{path}")
        if empty == "0":
            atomic(dest, b"")
        elif row:
            src = run / "files" / checked_path(json.loads(row[0])["file"])
            if dest != src:
                atomic(dest, src.read_bytes())
        else:
            raise ValueError(f"missing blob for {project}: {path}")
    else:
        method, url, work, *extra = args
        key = f"{method} {url}"
        if command == "read":
            if lookup(key, Path(work), not settings["offline"], extra[0] if extra else None):
                return 0
            if settings["offline"]:
                print(f"{os.environ['ITO_DOWNLOAD_MISSING']} {url}", file=sys.stderr)
            return 3
        with sqlite3.connect(run / "download.sqlite", timeout=30) as db:
            save(db, key, url, extra[0], Path(work), *extra[1:])
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, ValueError, KeyError, sqlite3.Error) as exc:
        sys.exit(f"itotadori: {exc}")
