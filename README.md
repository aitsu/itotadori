# Aitsu Itotadori

[Deutsch](LIESMICH.md)

Itotadori is a Bash CLI for comparing locked Composer package versions across GitLab projects and searching their tracked files without cloning them. Use it to answer questions like **“Which of our Drupal sites still use Token below 1.16.0, and on which branches?”**

Choose English or German with `--lang en` or `--lang de`. Without an override, Itotadori uses your terminal language and falls back to English. [Language settings](docs/setup.md#language)

## Example report

Which projects pin `drupal/webform`, and which version did the last successful PROD job build from?

```bash
./bin/itotadori scan --view all --stages PROD --package drupal/webform --include-missing
```

An excerpt for two fictional projects:

| Project | Branch or stage | Locked Webform version |
|---|---|---|
| City Portal | Branch `ref` | 6.3.3 |
| City Portal | Stage `PROD` | 6.3.1 |
| City Library | Branch `main` | n/a |

City Portal's `ref` branch already pins 6.3.3. The last successful PROD job ran on a commit that still pinned 6.3.1. On City Library's `main` branch, the lockfile was readable and contained no Webform entry (`n/a`).

## Try it offline

Run this command from the checkout on macOS or Ubuntu with Bash 3.2+ and jq 1.6+. It reads the included fixture offline, without a token or `.env`. [Requirements and installation](docs/setup.md#requirements)

```bash
./bin/itotadori scan --file ./tests/fixtures/composer.lock --package drupal/token
```

The example lockfile pins Token to **1.15.0** and Drupal Core to **10.4.6**. Use `--package drupal/core` to check Core, or point `--file` at your own lockfile.

## Scan your GitLab projects

1. Create your private configuration with `(umask 077; cp -n .env.example .env)`.
2. Edit `.env` and set `GITLAB_URL`, `GITLAB_TOKEN` and `GITLAB_GROUP`. A group includes its subgroups. To select individual projects, set `GITLAB_PROJECTS` to a list or catalog path. [Configuration examples](docs/setup.md#select-projects)
3. Run the package scan from the checkout.

```bash
./bin/itotadori scan --package drupal/token
```

Use `--view branches` to read locks at branch heads and `--view stages` to read locks at the commit of each stage’s last successful deployment job. Choose `--view all` for both. Each branch or stage gets a separate row per package.

```bash
./bin/itotadori scan --view branches --branches main,release --package 'drupal/token:<1.16.0'
./bin/itotadori scan --view stages --stages PROD --package drupal/token
```

For a persistent branch selection, set `ITOTADORI_BRANCH_FILTER=main,test,ref` in your `.env`. It filters each project’s effective branch list, including named profiles. Use `--branches` to override it for one scan.

**For repositories using `main` or `master`, list only `main`** in the project’s branch list and in the filter. With `--branches main`, Itotadori reads `main` when present and automatically uses `master` when `main` is absent. For uppercase branch names, use `MAIN` to cover `MASTER`. For a deployment stage, set `source_branch` to the exact branch of the pipeline that runs its job.

For a group scan, set `GITLAB_GROUP`, leave `GITLAB_PROJECTS` empty and point `ITOTADORI_BUILDERS_FILE` at either `./config/builders.json` or `./config/builders.yml`. Create that file with one of the equivalent definitions below. Its REF job and two alternative PROD job names apply to the group and its subgroups.

```json
{
  "stages": {
    "REF": {"source_branch": "ref", "job": "deploy-preview"},
    "PROD": {"source_branch": "ref", "job": ["deploy-production", "deploy-prod"]}
  }
}
```

```yaml
stages:
  REF: {source_branch: ref, job: deploy-preview}
  PROD:
    source_branch: ref
    job:
      - deploy-production
      - deploy-prod
```

Define `job` once per stage. If only one of the names exists in a project, its successful runs count. If a job was renamed and both names occur in the history, the latest successful completion on the source branch wins. List order gives no priority.

A manual PROD job can run on `ref`. Until it finishes successfully, PROD can show an older version than REF. Set `source_branch` to the branch of that pipeline even when PROD has no branch of its own. If a project deploys CI from a dedicated `ci` branch, set CI to `ci`. When its release pipeline moves to `main`, set PROD to `main`.

To disable both stages explicitly, use `"REF": null, "PROD": null` inside `stages`. This also works in a profile or a project override, independently of the branches you scan.

Without a project manifest the scan uses only shared settings. Per-project exceptions require a manifest mapping project keys to GitLab paths.

To use profiles, copy the templates with `cp -n config/examples/*.json config/` and set `GITLAB_PROJECTS=./config/projects.json`. Edit the example paths, branches and job names to match your repositories. The `EXTERNAL` profile defines CI and TEST deployments. Intranet scans `main`, `ci` and `test`, with the CI job on `ci`. City Portal scans `main` (resolved to `master` when `main` is absent) and `test`, with the CI job explicitly on `master`. A PROD-only scan counts these projects as “PROD not configured” and skips their GitLab requests. [Profile example](config/examples/builders.json) · [Scan selection](docs/reports.md#branches-and-stages)

**Using YAML directly:** Copy the `.yml` templates instead and set `GITLAB_PROJECTS=./config/projects.yml`. The manifest references the three YAML companions. Use Python 3 with PyYAML (Ubuntu package `python3-yaml`) or Ruby with Psych and JSON. [Check your parser](docs/setup.md#yaml-catalogs)

Append `--with-csv` to a scan to export the report to `itotadori.csv` for Excel. To find the regular Open Sans font across projects, run `./bin/itotadori find --name 'OpenSans-Regular.ttf'`.

## Work from downloaded files

For repeated queries, add `--download` to a GitLab `scan`, `find` or `grep`. The first run captures its inputs. Subsequent runs read that snapshot without a token or network requests. Change the package, version constraint, filename pattern or search text within the captured scope. The location and capture time appear on stderr.

```bash
./bin/itotadori scan --download --package drupal/token
./bin/itotadori scan --download --package drupal/webform
./bin/itotadori scan --refresh --package drupal/webform
```

`--refresh` checks project, branch and deployment state on GitLab and reuses available immutable files. A complete run publishes the updated snapshot. An interrupted or incomplete run leaves the previous snapshot available. Package scans have their own snapshot. File and content searches share another. `find` captures the directory inventory. To add file contents for a later text search, run `grep --refresh` with the desired path and filename filters. A query outside the captured scope reports what is missing and exits with an error.

Snapshot capture uses the GitLab REST API and requires Python 3 with SQLite. The usual API mode and lockfile cache settings apply to live runs. The private download directory is under `ITOTADORI_CACHE_DIR` (default `${XDG_CACHE_HOME:-$HOME/.cache}/itotadori`). For a catalog entry with `path: team/portal`, even with an empty `GITLAB_GROUP`, the layout is:

```text
downloads/gitlab.example.org/team/portal/
  stand-scan.json
  stand-search.json
  commits/<full-commit-id>/baum.json
  commits/<full-commit-id>/dateien/composer.lock
  commits/<full-commit-id>/dateien/web/themes/portal.css
```

The two manifests describe their respective capture, and `baum.json` lists files in captured directories. Original repository filenames are preserved. Instance URL prefixes are escaped in the instance directory name. Downloaded private files remain readable locally after GitLab access changes. To discard snapshots and their files, remove the corresponding instance directory under `downloads/` when no scan is running.

## Guides

- [Setup and project catalogs](docs/setup.md) — dependencies, GitLab access, project lists and team assignments.
- [Package reports](docs/reports.md) — Composer constraints, branch and stage reports, PROD verification, JSON, CSV and exit codes.
- [File and content search](docs/search.md) — filename patterns, literal text, size limits and request counts.
- Profile a GitLab package scan with `./bin/itotadori scan --package drupal/webform --profile --concurrency 4`. [Performance and benchmarks](docs/performance.md)
- [GitLab diagnostics](docs/gitlab.md) — API selection, deployment history, cache and transfer statistics.

[Changelog](CHANGELOG.md) · [Roadmap](ROADMAP.md)

## License

[MIT License](LICENSE) · [Third-party notices](THIRD-PARTY-NOTICES.md)
