# Changelog

## 1.1.0

- Add opt-in local snapshots to GitLab `scan`, `find` and `grep`. Use `--download` for repeatable offline queries and `--refresh` to update branch and deployment evidence.
- Store selected files under the GitLab instance, full project path and full commit ID. Project manifests and directory inventories make the downloaded scope inspectable.
- Reuse immutable inputs during refresh. Incomplete runs preserve the previous published snapshot.

## 1.0.0

- Compare Composer package versions across local and GitLab lockfiles, including development dependencies. Filter by package name and Composer version constraint.
- Report branch heads and deployments independently. For each configured stage, read the lockfile at the commit of the last successfully completed matching job on its source branch. This includes late manual deployments and alternative job names.
- Select projects by group or catalog, assign per-project profiles and filter branches across profiles. Use JSON or YAML configuration.
- Search tracked files by name or content, export reports as JSON or CSV, and use the CLI in English or German. GitLab package scans support bounded concurrency, request profiling and caching of verified lockfiles.

## Development history

The first development milestone is 0.0.1. Subsequent milestones are numbered retrospectively. A new feature increments the minor version and resets the patch number to zero. Fixes, formatting updates and renames increment the patch number. Each entry describes the behavior at that point in development.

### 0.18.3

- The English and German quick starts include a Webform report comparing a branch with the commit of the last successful PROD job. The example also shows how an absent package appears in a readable lockfile.
- The file search examples use the filename `OpenSans-Regular.ttf`.

### 0.18.2

- The Ubuntu and macOS test workflow uses `actions/checkout@v7` and `actions/setup-python@v7`. Both actions run on Node.js 24.

### 0.18.1

- The example profile is now named `EXTERNAL`. The JSON and YAML templates show CI deploying from `ci` at one site and from `master` at another. Profile names in personal catalogs remain user-defined.

### 0.18.0

- Set `ITOTADORI_BRANCH_FILTER` in the environment or `.env` to apply a branch filter across project profiles. An explicit `--branches` takes precedence.
- Duplicate `job` fields in a JSON stage definition now include an example of the job-name list syntax in the error message.
- The setup guide and bundled JSON and YAML builders examples show how to configure alternative deployment job names for one stage.

### 0.17.0

- A stage’s `job` accepts a single exact name or a list of alternative names. The latest successful completion across these names supplies the lockfile commit.
- GraphQL stage scans can read pipelines on the configured source branches when a project has a long history of unrelated jobs. Late manual deployments and retried jobs remain eligible across pages.

### 0.16.0

- Profile GitLab package scans by operation, transfer timing, concurrency and immutable-object reuse. Progress reports the effective project, branch and stage counts on stderr.
- Set `--concurrency 1..8` or `ITOTADORI_API_CONCURRENCY` to scan independent projects in parallel. The default is sequential. A shared, bounded backoff handles rate-limited requests.
- Reuse immutable lock evidence within a scan and batch eligible GraphQL reads for deployment reports. Branch heads and completed deployment jobs are resolved afresh.
- Branch profiles now read the lockfile at the reported commit SHA. Branch-only GraphQL scans can require an additional round trip. [Benchmark results](docs/performance.md#measured-results)

### 0.15.0

- Invalid stage settings now identify the builders file and the affected configuration field. Both YAML readers preserve unquoted null in stage definitions so the same required-field checks apply to JSON and YAML.
- Shared and profile stage maps now accept a whole stage set to null, matching project overrides. A disabled stage is skipped even if its namesake branch exists.
- Added regression coverage for independent deployment jobs on a shared source branch, including manual deployments and the lockfile at the last successful job's commit.

### 0.14.0

- Choose English or German for the CLI with `--lang` or `ITOTADORI_LANG`.
- Local scans accept one `--file` per invocation and report repeated file options as a usage error.
- Scan a local Composer lockfile offline or compare locked package versions across GitLab projects and branches. Select exact package names and apply Composer version constraints.
- Discover projects across a GitLab group and its subgroups. Set `ITOTADORI_BUILDERS_FILE` to share deployment branches and job names across the group without a project catalog.
- Assign reusable branch and deployment stage profiles to projects. Select branches, stages or both. Each stage reports the lockfile at the commit of its last successful deployment job.
- Inspect branch and stage mappings and optionally verify the production deployment against GitLab job or environment evidence.
- Find tracked files by name or search their contents for literal text.
- Manage project, client and team assignments in local catalogs. Export scan results as a table, JSON or Excel-compatible CSV.
- Diagnose GitLab API access, reuse verified lockfiles and measure request counts and transfer sizes.
- The default PROD verification job is `build-deploy-prod`. The example catalogs use `Example City (Intranet)` and `Example City (City Portal)`.

[Quick start](README.md) · [Package reports](docs/reports.md) · [GitLab diagnostics](docs/gitlab.md)

### 0.13.2

- Application settings use the `ITOTADORI_` prefix. `scan --with-csv` writes to `itotadori.csv`. [Configuration template](.env.example)

### 0.13.1

- The application is now called Aitsu Itotadori. Run all subcommands with `itotadori`. The default cache is now stored under `itotadori/blobs-v1` in the user's cache directory.

### 0.13.0

- `scan --with-csv` writes an additional CSV file in the working directory. `--csv-only` writes Excel-compatible CSV to stdout. Both options reuse the scan report. [Excel export](docs/reports.md#export-to-excel)

### 0.12.1

- JSON and YAML catalog templates now live in `config/examples/`. Put personal catalogs in `config/`. [Setup and migration](docs/setup.md#project-catalogs)
- Removed the `order` field and its column from project lists and scan reports. Existing catalog files remain readable.
- The final statistics display download, upload and other data sizes in decimal units such as kB and MB. [Request statistics](docs/gitlab.md#interpret-the-statistics)

### 0.12.0

- Four JSON files configure projects, team members, clients and PROD jobs. Bash and jq read them directly. `convert-yaml` converts existing YAML files and updates their catalog references. [Setup](docs/setup.md#project-catalogs) · [Migration](docs/setup.md#convert-yaml-catalogs)

### 0.11.0

- Set each of the four YAML paths separately in `.env` or override a path for one run. Existing `files` entries provide defaults for individual companion files. [Paths and precedence](docs/setup.md#project-catalogs)

### 0.10.0

- `GITLAB_PROJECTS=./yml/projects.yml` selects a local catalog of projects, team members, client orders and PROD jobs. Project mappings share a `Client (Project)` key. [Setup and examples](docs/setup.md#project-catalogs)
- Configure job names globally or per project. If several configured names match jobs in the same pipeline, the report displays `Job mehrdeutig` (ambiguous job). [PROD verification](docs/reports.md#verify-production)

### 0.9.0

- `scan --package 'drupal/webform:<6.3.4'` finds projects with a matching locked version on at least one scanned branch. Use `--constraint` for a shared constraint or specify a constraint per package in the configured list.
- Table and JSON output identify matches by branch. With `--include-missing`, the report distinguishes out-of-range versions, absent packages and unknown results. The final statistics also distinguish these outcomes.
- Bash and jq evaluate versions locally using the lockfiles already read. The tests include 356 reference cases from `composer/semver` 3.4.4. [Examples and output fields](docs/reports.md#composer-version-constraints)

### 0.8.1

- Headings and blank lines separate the final statistics. In a terminal, API requests, errors and REST fallbacks appear on separate lines. [Statistics guide](docs/gitlab.md#interpret-the-statistics)

### 0.8.0

- `projects` lists configured projects offline. Project metadata includes the project code, name, client, priority, status and team assignments.
- `--client`, `--priority` and `--developer` filter both the project list and the selection used by `scan`, `find` and `grep`. Use `scan --with-project-info` to include metadata in the package report. [Configuration and examples](docs/setup.md#project-filters-and-inline-metadata)

### 0.7.0

- `grep --text 'fonts.googleapis.com' --name '*.css,*.scss,*.twig'` searches tracked text files for a literal string. Both table and JSON output report the project, branch, path and line number.
- Configure per-file and total size limits on the command line or in `.env`. Both APIs check file sizes and blob IDs. Each project reuses identical content. Verified matches remain available if a read fails or the size budget runs out. [Examples and statistics](docs/search.md#search-file-contents)

### 0.6.0

- `find --name 'open_sans.*' --name '*.woff2'` searches the configured projects' repository trees. Both table and JSON output report the project, actual branch and full repository-relative path.
- Use `--path` to limit the search to a directory, `--ignore-case` for case-insensitive matching and `--project` to select one project.
- All patterns share the same tree pages. Branches at the same commit share a tree traversal within a project. The statistics count tree pages, API requests and bytes transferred.

### 0.5.0

- GitLab scans request compressed HTTP responses by default. The statistics report transferred and decompressed sizes.
- `scan --cache` and `doctor --cache` reuse verified lockfiles by Git blob ID. GraphQL batches missing content per project. REST checks file metadata at each commit.
- Enable the cache in `.env` for repeated runs. Use `cache status` to see its size and `cache clear` to empty it. Scan statistics count bytes reused and content fetches required.

### 0.4.0

- `doctor --project` checks a single project. It identifies the actual branches and any fallback branch and provides links to commits, lockfiles, pipelines and jobs.
- With PROD verification enabled, the project diagnosis fetches extra history to distinguish current deployment evidence from earlier successes. Other invocations skip this history request.
- The table distinguishes branch columns from stage columns. PROD labels include `manuell offen` (awaiting manual action), `fehlgeschlagen` (failed) and `anderer Commit` (different commit). JSON retains `status` and `same_as` and adds `reason` when deployment cannot be confirmed.

### 0.3.0

- Select multiple exact package names with `--package drupal/webform,drupal/ckeditor`, repeated `--package` options or the package list in `.env` via `--env-package-list`. These selections can be combined.
- The table includes projects without matches. A missing package in a readable lockfile now displays as `n/a`, replacing the dash. Use `--only-present` to show matches only.
- JSON returns matches by default. `--include-missing` adds missing project/package combinations and their status.
- The statistics report project and package coverage, output rows, payload sizes and timings. In the full report, enabling PROD verification also checks projects without package matches. This can require additional REST requests.

### 0.2.0

- Optional deployment verification adds a PROD column. Itotadori checks the configured job against the current commit of the last configured stage. A successful check displays `wie REF` (“same as REF”) or the equivalent label for a renamed stage. An unconfirmed deployment displays `unbekannt` (unknown).
- Without a configured environment, Itotadori checks the latest branch pipeline. With an environment, it checks the most recently created deployment and its job. `doctor` tests the selected method on one project.
- PROD verification is off by default. Local file scans run entirely offline.

### 0.1.1

- When a project has no `main` branch, Itotadori automatically uses `master` for MAIN and, where applicable, for CI. Existing `.env` files already support this fallback. JSON records the actual branch used.

### 0.1.0

**Upgrading from 0.0.1.** Existing `.env` files use the default branches `main,ci,test,ref` and automatic API selection. If your branch names differ, update the stage configuration. Scripts that consume GitLab JSON should check the stage status (for example, `.stages.REF.status`) before reading its version from `.stages.REF.version`. [Stage configuration](docs/reports.md#branches-and-stages)

- Automatic API selection fetches a project's branches and lockfiles together through GraphQL and falls back to REST on incompatible instances. Set the mode to `graphql` or `rest` to select one API.
- `doctor` checks GitLab access and tests the query on one project. Scans and diagnostics report their final request counts on stderr.
- The GitLab table compares package versions per project and branch. Column order, stage names and optional branches are configurable. By default, CI falls back to MAIN when its branch is missing.
- GitLab JSON groups matches under `stages`. The `composer_section` field identifies the originating section as `packages` or `packages-dev`. The local table shows the source, package and locked version.
- `--version` reads the release number from `VERSION`.
- The configuration includes fields for future PROD verification. In this release the report uses repository data only.

### 0.0.1

The first development milestone supports offline lockfile scans, GitLab groups and project lists, package filtering, and table or JSON output. GitLab scans read each project's default branch.
