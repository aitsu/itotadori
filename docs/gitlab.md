# GitLab diagnostics and performance

## Choose an API

Run `./bin/itotadori doctor` to check authentication and capabilities. With a project selection or group, it tests the first selected project for readable branches and lockfiles. Without either, it checks access only. In automatic mode it probes both APIs. A forced mode checks only that API.

| `ITOTADORI_API_MODE` | Scan behaviour |
|---|---|
| `auto` (default) | Start with GraphQL. Fall back to REST for incompatible queries or endpoints. A size-limit fallback can be restricted to the affected project or object. Access and network errors yield partial results |
| `graphql` | Use project paths directly. Profile scans combine branch heads and the first jobs page when supported, then batch lockfile lookups at the selected commit SHAs |
| `rest` | Resolve full paths to numeric project IDs, read the branch inventory and fetch files at pinned commit IDs |

Both APIs paginate groups, include subgroups and exclude projects shared into a group from elsewhere. For a one-run comparison, use `ITOTADORI_API_MODE=rest ./bin/itotadori scan --package drupal/token`. [GitLab GraphQL](https://docs.gitlab.com/api/graphql/) · [REST branches](https://docs.gitlab.com/api/branches/) · [Repository files](https://docs.gitlab.com/api/repository_files/)

## Requests for stage profiles

For a project with at least one selected deployment stage, Itotadori shares one history traversal across the selected stages, then resolves the root lockfile at each distinct successful job commit. Branches and stages in the same project share commit results. GraphQL can use the project path directly. REST also resolves the numeric project ID when discovery has not already supplied it. A stage-only scan skips branch inventory. When the local profile excludes every requested stage, it skips the project entirely. Group discovery has its own request count.

The successful job with the latest completion time across all exact names for the stage determines its commit. All alternatives share the same history scan. [Job list examples](setup.md#multiple-job-names-per-stage) With GraphQL, a full first page dominated by unrelated pipelines can trigger a scan of pipelines on the configured source branches. It pages through regular pipelines, child pipelines and their build attempts, including retries, without a creation-date cutoff. If the server cannot provide this evidence, Itotadori continues the project job history from the saved cursor. REST reads project jobs in pages of 100. In `--profile`, compare `graphql.job-history` and `graphql.ref-history` together. A combined branch and stage scan can also obtain the first page with `graphql.heads`. In a long-lived project, history can account for most requests. GraphQL batches commit lookups and can reuse verified content across authorized projects. [Branch and stage selection](reports.md#branches-and-stages)

## Diagnose one project

```bash
./bin/itotadori doctor --project team/portal
./bin/itotadori doctor --group team --project portal
ITOTADORI_VERIFY_PROD=true ITOTADORI_PROD_ENVIRONMENT= ./bin/itotadori doctor --project team/portal
```

Use a full project path, same-instance HTTPS project URL or a short name within the selected group. The report shows the branch behind each column, links the commit and readable lockfile, and explains any fallback to another branch. With PROD verification enabled it links the pipeline and job. For example, a successful pipeline can still show `manuell offen` when its deployment job awaits a manual start.

In `doctor`, a targeted diagnosis with PROD enabled fetches extra history. With a configured environment, one additional query compares the latest created deployment attempt with the last successful deployment. REST sorts successful deployments by completion time. GraphQL uses GitLab's last successful deployment. Without an environment, Itotadori checks up to three pages of 100 project jobs, matching exact job name and source branch, excluding tags and ordering attempts by their start or finish times. A notice identifies a truncated search window. [Project jobs](https://docs.gitlab.com/api/jobs/#list-all-jobs-for-a-project) · [Deployments](https://docs.gitlab.com/api/deployments/)

An older success does not confirm the latest attempt. If someone subsequently plays an older job for a different commit, the detailed diagnosis can report `widersprüchlich` (conflicting evidence). A normal scan only checks the current evidence. History errors keep available results and give exit code `1`. Use `auto` when GraphQL supports the locks but only REST can supply history. [PROD settings and labels](reports.md#verify-production)

## Cache lockfiles

```bash
./bin/itotadori scan --cache --package drupal/token
./bin/itotadori scan --cache --package drupal/token
./bin/itotadori cache status
```

If blob metadata is available and content is unchanged, the second run shows zero content fetches (`Inhaltsabrufe`). The cache is off by default. Set `ITOTADORI_CACHE=true` or use `--cache` / `--no-cache` for one GitLab scan or diagnosis. `cache status` shows location, count and size offline. `./bin/itotadori cache clear` deletes the cached lockfiles.

The cache stores complete lockfiles, including private package names and repository URLs. Its default location is `${XDG_CACHE_HOME:-$HOME/.cache}/itotadori/blobs-v1`. Set `ITOTADORI_CACHE_DIR` to an absolute path for another base directory. Cache directories use mode 700 and files use 600. Entries persist until cleared.

Each scan reads current blob IDs with the supplied credentials. Identical contents can be reused across branches, projects and package filters. A new blob is fetched at its pinned commit, checked against the Git checksum and validated as a lockfile. Access or network errors still mark a scan incomplete. Branch inventory and deployment evidence are requested afresh. Instances without usable blob metadata can fall back to direct content requests.

## Interpret the statistics

Each selected project/package pair counts once regardless of branch count or stage aliases. The summary counts evaluated combinations, hits and output rows, plus complete and incomplete GitLab projects. A confirmed hit on any readable lock counts as present. A pair counts as absent when at least one lock is readable and the relevant branches rule out a hit. Unresolved gaps without a hit count as unknown. Version filters add match counts. Hiding rows with `--only-present` preserves the totals. PROD verification adds evidence rather than a package hit.

For GitLab, stderr includes transfer sizes, elapsed time and API counters. Download and upload measure HTTP payload bytes. Headers, TLS overhead and server CPU load are outside this measurement. Sizes use decimal units such as `1.2 kB` and `100 MB`. The runtime breakdown distinguishes cumulative curl time from the wall time during which at least one API call was active. Missing measurements and interrupted attempts are counted. Use `--profile` for operations, median, P95 and object statistics. The compression difference is the uncompressed size minus transferred payload size for fully received compressed responses. Servers choose whether to compress. Set `ITOTADORI_HTTP_COMPRESSION=false` to turn off the request for compression. [Interpret a profile](performance.md#interpreting-a-profile)

Cache hits count branch files whose content was already available. Reused bytes report original content sizes. Content fetches count requested files even if GraphQL batches them in one HTTP call. `Nutzdaten` includes the actual transferred payload of content and metadata. In a terminal, counters appear on separate lines. Redirected stderr ends with a single API summary line. `Lockdateien` counts successfully evaluated files even when the package is missing. A confirmed 404 for an absent file contributes to HTTP counters. Use the exit code to determine whether results are complete.

### Example request counts

For the legacy branch matrix, assume sequential execution, 25 explicitly selected projects, three distinct branch commits with readable locks each, a single branch inventory page, and no retries or group discovery. Each column gives the total for a separate scan.

| Cache state, PROD check disabled | GraphQL | REST |
|---|---:|---:|
| Off | 25 | 125 |
| Empty, 75 distinct blobs | 50 | 200 |
| Empty, all locks identical | 26 | 126 |
| Warm, all contents unchanged | 25 | 125 |

GraphQL batches blob IDs per project and fetches its outstanding contents together. REST reads project metadata and branch inventory once per project and, with caching, makes one HEAD per distinct branch commit plus one GET per missing content. A local file scan sends zero API requests.

| Cache off, successful PROD check with matching job on the first page | GraphQL | REST |
|---|---:|---:|
| Without PROD | 25 | 125 |
| GitLab environment evidence | 25 | 150 |
| Branch pipeline and job evidence | 25 | 175 |

GraphQL can bundle PROD verification with the project query. REST checks an environment or branch pipeline per project with a readable reference lock. In pipeline mode, a matching commit also needs job pages. Multiple allowed names may require more pages to rule out ambiguity. With `--only-present` and the default JSON selection, REST skips PROD checks for projects with no hits. Actual counters reflect pagination, failures and fallbacks.

## Offline tests

Run `./tests/run.sh` from the checkout. The suite calls the real CLI against fixtures and a curl replacement. It exercises both APIs, subgroup pagination, branch fallbacks, job and deployment evidence, cached and partial results, catalogs, searches and exports. YAML conversion tests use an installed parser. Version comparisons include 356 reference cases from `composer/semver` 3.4.4. The tests run without GitLab credentials, PHP or Composer. [Reference cases](https://github.com/composer/semver/blob/3.4.4/tests/SemverTest.php) · [Version parser cases](https://github.com/composer/semver/blob/3.4.4/tests/VersionParserTest.php) · [Upstream license](../licenses/composer-semver.txt)
