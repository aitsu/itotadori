# Aitsu Itotadori roadmap

## 1.0.0

The first stable release includes the development milestones below. Their numbers document the development sequence. The release tag is `v1.0.0`. [Release summary](CHANGELOG.md#100)

## Development milestones

| Milestone | Feature |
|---|---|
| [0.0.1](CHANGELOG.md#001) | Scan a local lockfile or the default branch of each selected GitLab project. |
| [0.1.0](CHANGELOG.md#010) | Compare branches, let CI fall back to MAIN when its branch is missing, and check GraphQL and REST access with `doctor`. |
| [0.1.1](CHANGELOG.md#011) | Use `master` for MAIN when `main` is missing. |
| [0.2.0](CHANGELOG.md#020) | Optionally verify the PROD job for the current commit of the last configured stage. |
| [0.3.0](CHANGELOG.md#030) | Compare multiple packages in one scan, include projects without matches, and report transfer sizes and timings. |
| [0.4.0](CHANGELOG.md#040) | Inspect a project's branches, latest PROD attempt and earlier successful deployments with `doctor --project`. [Project diagnostics](docs/gitlab.md#diagnose-one-project) |
| [0.5.0](CHANGELOG.md#050) | Request HTTP compression, reuse identical lockfiles and measure transferred bytes. [Local cache](docs/gitlab.md#cache-lockfiles) |
| [0.6.0](CHANGELOG.md#060) | Find tracked files by name and path with `find` and report matches by actual branch. [Examples and request counts](docs/search.md#find-files-by-name) |
| [0.7.0](CHANGELOG.md#070) | Search tracked file contents with `grep` and report the project, branch, path and line number. [Examples and size limits](docs/search.md#search-file-contents) |
| [0.8.0](CHANGELOG.md#080) | View project details and team assignments offline, filter by client, priority or developer, and include those details in scan results. [Configuration and examples](docs/setup.md#project-filters-and-inline-metadata) |
| [0.8.1](CHANGELOG.md#081) | Group the final statistics with headings and blank lines. |
| [0.9.0](CHANGELOG.md#090) | Apply Composer version constraints to local or GitLab lockfiles without PHP. Set a shared constraint or one per package. [Syntax and results](docs/reports.md#composer-version-constraints) |
| [0.10.0](CHANGELOG.md#0100) | Link projects, team members, client orders and PROD jobs across four YAML files. Define shared job names and project-specific overrides. [Project catalogs](docs/setup.md#project-catalogs) |
| [0.11.0](CHANGELOG.md#0110) | Set the four YAML paths independently in `.env` and override individual paths for one run. [Configuration](docs/setup.md#project-catalogs) |
| [0.12.0](CHANGELOG.md#0120) | Read four independently configured JSON files with jq. Convert existing YAML catalogs locally with `convert-yaml`. [Setup and migration](docs/setup.md#project-catalogs) |
| [0.12.1](CHANGELOG.md#0121) | Keep catalogs under `config/`, remove the client order column and display transfer sizes in human-readable units. |
| [0.13.0](CHANGELOG.md#0130) | Write an additional CSV file with `--with-csv` or send CSV to stdout with `--csv-only`. [Excel export](docs/reports.md#export-to-excel) |
| [0.13.1](CHANGELOG.md#0131) | Rename the application to Aitsu Itotadori and the CLI command to `itotadori`. |
| [0.13.2](CHANGELOG.md#0132) | Use the `ITOTADORI_` prefix for application settings and write Excel exports to `itotadori.csv` with `--with-csv`. |
| [0.14.0](CHANGELOG.md#0140) | Use English or German reports, discover groups with shared builders and select branch heads or independent deployments by profile. [Stage evidence](docs/reports.md#branches-and-stages) |
| [0.15.0](CHANGELOG.md#0150) | Disable stages per profile or project and diagnose invalid builder fields before a scan. |
| [0.16.0](CHANGELOG.md#0160) | Batch immutable lockfile reads, bound concurrency and profile GitLab requests by operation. [Benchmarks](docs/performance.md) |
| [0.17.0](CHANGELOG.md#0170) | Configure alternative deployment job names and narrow long histories to the matching source branches, including late manual deployments. |
| [0.18.0](CHANGELOG.md#0180) | Apply a branch filter across profiles from the environment and diagnose duplicate job fields. |
| [0.18.1](CHANGELOG.md#0181) | Configure CI on `ci` or `master` for externally operated sites in the JSON and YAML examples. [Builder examples](docs/setup.md#external-projects-with-different-ci-branches) |
| [0.18.2](CHANGELOG.md#0182) | Run the checkout and Python setup steps on Node.js 24 in CI. |
| [0.18.3](CHANGELOG.md#0183) | Illustrate branch and deployment versions with a [Webform report](README.md#example-report) and show how to [find a font by filename](docs/search.md#find-files-by-name). |

## Planned

This proposal has no target release yet.

### Optional administrative details per website

Allow each `Client (Project)` entry to record a client order and a supervisory authority. Both fields are optional. For example, one website might list the authority responsible for it while another leaves the field empty.

## Versioning

After 1.0.0, new features receive a minor release and bug fixes receive a patch release. Keep the release number in `VERSION` without a `-dev` suffix. When publishing a release, verify the CLI version, run the tests and push the release commit with its annotated tag.
