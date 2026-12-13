# Search GitLab repositories

Both search commands use the configured projects or group (including subgroups) and branches. Select one project with `--project` or switch groups with `--group`. Results use actual branch names, including a resolved `master`. A missing optional branch such as `develop` adds no duplicate rows. [Project selection](setup.md#select-projects) · [Branch configuration](reports.md#branches-and-stages)

## Find files by name

```bash
./bin/itotadori find --name 'OpenSans-Regular.ttf'
./bin/itotadori find --name 'OpenSans*.ttf' --name '*.woff2'
./bin/itotadori find --project team/portal --path web/themes --name '*.woff2' --ignore-case --format json
```

Patterns match the whole filename within its directory. Use `*` for any number of characters and `?` for one character. Other characters, including dots and brackets, are literal. Quote patterns so your shell passes them to Itotadori. Repeat `--name` or pass a comma list such as `'*.ttf,*.woff2'`. A file matching several patterns appears once per branch.

`--path` restricts the search to that directory and its descendants. `--ignore-case` applies to names and the directory path. Each hit contains the full GitLab project path, actual branch and repository-relative path. For example, a JSON result could be `[{"source":"team/portal","branch":"release","path":"web/themes/portal/fonts/OpenSans-Regular.ttf"}]`.

Filename searches read tree metadata. All patterns share the same pages and branches at the same commit share a traversal within a project. With a case-sensitive directory filter, GitLab starts at that path. Case-insensitive searches compare paths locally from the root. When REST returns 404 for a directory, Itotadori checks the nearest readable parent to distinguish a missing directory from an inaccessible one. [GitLab tree API](https://docs.gitlab.com/api/repositories/#list-all-repository-trees-in-a-project)

## Search file contents

```bash
./bin/itotadori grep --text 'fonts.googleapis.com' --path web/themes --name '*.css,*.scss,*.twig'
./bin/itotadori grep --project team/portal --text 'Open Sans' --name '*.css' --ignore-case --format json
```

`--text` matches a literal, single-line string. Without a filename filter, all names qualify. `--ignore-case` also applies to the search text. A hit identifies the project, actual branch, repository-relative path and 1-based line number. The JSON reports locations only. Each matching line appears once per branch and path.

| Limit | Default | One-run override |
|---|---:|---|
| `ITOTADORI_GREP_MAX_FILE_BYTES` | 1 MiB (1048576 bytes) | `--max-file-bytes` |
| `ITOTADORI_GREP_MAX_TOTAL_BYTES` | 20 MiB (20971520 bytes) across all projects | `--max-total-bytes` |

Before downloading content, Itotadori checks the reported size. Each attempted fetch counts its uncompressed size toward the run's budget, including failed attempts or API switches. A file over budget is reported on stderr and smaller files can still fit. UTF-8 text is searched in a private temporary directory. Binary files and invalid UTF-8 are reported and skipped as processed.

Both commands return a sorted JSON array with `--format json`. A complete search with no hits returns `[]` and exits with `0`. Access errors, missing required branches or limits that prevent a complete search preserve confirmed hits and give exit code `1`. Diagnostics and statistics go to stderr.

## Estimate request counts

For 25 explicitly selected projects with three different branch commits each and one tree page per commit, filename search takes 100 GraphQL requests (25 projects + 75 tree pages) or 125 REST requests (including 25 branch lists). Group discovery and larger trees add pages.

Content search adds metadata and content requests. GraphQL batches metadata for up to 50 paths per commit. REST uses one HEAD request per path and commit. Identical content is searched once per project. If the example above has two different 4 KiB files per commit, all 150 blobs are distinct and each request succeeds on its first attempt, the content scan uses 325 GraphQL requests or 425 REST requests. It consumes 600 KiB of content budget. Transfer statistics include HTTP payloads for metadata as well as file contents. [GitLab file metadata](https://docs.gitlab.com/api/repository_files/#get-file-metadata-only)
