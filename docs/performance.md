# Package scan performance

## Reproduce a scan

```bash
./bin/itotadori scan --view all --package drupal/webform --concurrency 1 --profile --format json > scan.json
./bin/itotadori scan --view all --package drupal/webform --concurrency 4 --profile --format json > parallel.json
```

Keep project selection, package list, stage and branch filters, API mode and cache state fixed. Compare completed scans and exit codes. A private instance can change between runs. Check branch and deployed commit SHAs when comparing results. The profile goes to stderr. Use a separate absolute `ITOTADORI_CACHE_DIR` under a temporary directory for a cold-cache experiment. Run the same command twice in that directory for the warm result.

## Reference implementation (milestone 0.15.0)

For the interrupted auto scan, cumulative curl time was 54.922 of 59.956 seconds (91.6%). The implementation issued one request at a time. It incremented request counters before invoking curl and recorded transfer statistics only after curl returned. The reported average of 1.248 s is consistent with 44 completed timings. The 45th attempt could have been in flight. A compressed-response count also excludes uncompressed and HEAD responses. The old requests-per-project figure used the number of transfer journal rows divided by projects counted so far. 44 / 3 rounds to 14.67. This ratio covers only that interrupted run. Those aggregate numbers do not identify the missing measurement.

In the profile view, a project with branches and stages could cost one GraphQL branch bundle, extra branch-list pages, **every** page of project jobs, and a content request for each distinct successful deployment SHA. A warm blob cache served branch reads, while stage reads still fetched content. A branch and a deployed commit could trigger separate reads. The lockfile counter counted successful evaluations, including reused content. Forty-five requests for thirteen evaluations is plausible. Identifying those forty-five operations retrospectively requires a request trace. The shorter REST and GraphQL runs ended at different points with different report options.

The catalog and `.env` from the observed installation were unavailable for the audit. For a profile scan, the new plan line counts the selected projects, requested branch slots and configured deployment stages after group discovery, project filters, profile replacement, project overrides and command selection. An optional branch still occupies a planned slot until GitLab resolves it. An explicitly disabled stage contributes zero. Legacy PROD evidence can depend on matching packages, so its plan count is shown as `?`.

## Request lifecycle

| Operation | Dependencies and HTTP cost |
|---|---|
| Catalog, metadata and effective plans | Read local JSON/YAML, apply CLI/environment settings, join metadata by project key, select targets and resolve per-project branch/stage plans. Zero requests. |
| Discovery | Explicit project paths need no group listing. Group mode reads one request per project-list page, including subgroups. REST group rows already carry numeric project IDs. |
| Branch inventory | REST reads project ID if needed, then one request per branch-list page including commit IDs. GraphQL can alias several branch resolutions in one project query and page the branch inventory. Branch listings are mutable and refreshed. |
| Job and deployment evidence | Profile stages share a history scan. GraphQL can narrow long histories to the configured source branches. Visible matching successes are ranked by completion time with a job-ID tiebreaker. Older pipelines can finish last. The branch-scoped history includes child pipelines and paginates build attempts. The legacy matrix has separate optional pipeline/job or environment verification. |
| File reads | Read only selected branches or successful deployment SHAs. A repository tree lookup can be needed to distinguish a missing lockfile from a masked access error. An absent successful deployment generates no lock read. |
| Package lookup | Read `packages` and `packages-dev` from the lockfile. Multiple package names and Composer constraints share the same retrieval. Filtering and matching run locally. |
| Report materialization | Sort and render the collected result once. `--with-project-info` adds local catalog data. `--with-csv` renders the same report to a file. Neither option adds GitLab requests. |

A full project job history can account for most requests. Compare history operations together when profiling a PROD-only scan. [History requests](gitlab.md#requests-for-stage-profiles) Stopping at the first success in job-ID or pipeline order would misidentify some manual deployments and retries. Filtering only for successful jobs would lose the status of the latest attempt. [GitLab project jobs API](https://docs.gitlab.com/api/jobs/#list-all-jobs-for-a-project)

A deployment job can run on a branch with any name. For a manual PROD job in a `ref` pipeline, use `"source_branch":"ref"` and a single `job` field listing the names used for that deployment, for example `"job":["deploy-production","deploy-prod"]`. Adding an alternative name on the same ref reuses the history traversal. Setting the entire stage to `null` disables the check. A configured job with `source_branch:null` is invalid. The evidence assumes the job deploys its own pipeline commit. An access error, missing success or missing lock is reported separately. [Stage evidence](reports.md#branches-and-stages)

## Which work can be shared

1. **Within a project**, the GraphQL profile query can return requested branch heads and the first jobs page together. Stages alone skip branch inventory. Resolve every selected branch or stage to a commit, collect distinct SHAs, then request the root lockfile by SHA. This also fixes a race in the original branch report: a branch could move between independently evaluated head and file fields. REST uses the same commit plan, reuses numeric IDs and reads at most one raw lock per distinct SHA in the no-cache path.
2. **Across commits or projects**, GraphQL can request up to four immutable lock descriptors at a time. Identical authorized blob IDs share one download and one package inventory, including with `--no-cache`. Cold content requests use up to four aliases and a budget of 4 MiB of expected raw lock data. A single larger object is requested on its own. If the server refuses a multi-object query for size or complexity, Itotadori retries smaller batches. Workers finish the blobs they claimed before waiting for others. A failed owner or an eight-second wait permits another bounded attempt. With one uncached SHA, an inline read avoids a metadata round trip. REST without blob headers can only discover identical content after the download.
3. **Across invocations**, the optional disk cache stores complete locks. A new scan freshly resolves mutable project, branch and deployment state. A project must provide readable metadata for that blob before a cache hit can supply its contents. Persistent reads verify the Git object hash. Private directories and temporary files plus an atomic rename protect readers from interrupted or concurrent writes. `cache status` and `cache clear` operate on published blobs. A hard process kill can leave an unpublished temporary file, which readers ignore. There is no automatic eviction. The package inventory is scan-local, so changing the requested packages or constraints takes effect on the next run. [Cache operation](gitlab.md#cache-lockfiles)
4. **For raw-only paths**, a locally computed content hash allows repeated parsing of large locks to be skipped, even when separate downloads are necessary. Hash tools are optional with persistence disabled. The threshold is 1 MiB. In a native microbenchmark, parsing a 1.83 MB lock took a median 49 ms across 13 repetitions. Hashing and reusing its inventory took 19 ms with coreutils and 31 ms with shasum. For a 531-byte lock, parsing took 9 ms versus 17–27 ms for hashing and reuse. Profiling calculates available content identities for small locks as well.

GitLab's upstream project jobs resolver limits this field to one call per GraphQL request. A cross-project alias bundle including multiple job histories therefore cannot serve as a portable optimization. Cross-project head-only batches could serve a narrower workload but would require separate failure, size and permission handling for every project. Known endpoint and schema incompatibilities for particular optimizations are remembered within the scan. Separate CLI invocations negotiate again. [GitLab project jobs resolver](https://github.com/gitlabhq/gitlabhq/blob/master/app/graphql/resolvers/project_jobs_resolver.rb)

## Interpreting a profile

- **Timing.** The CLI times the scan from configuration resolution through report generation. The legacy timing line labels the sum of curl durations “API”. The breakdown identifies that number as cumulative curl time. The benchmark times the entire CLI process. API-active time is the union of measured transfer intervals. Cumulative curl time sums per-request measurements and can exceed wall time. Time outside those intervals includes local work, backoff and scheduling. Local processing can also overlap other workers' requests, so this is not CPU time. Median and nearest-rank P95 use completed transfers with timing data. A request may be both completed and failed. A retry is a new attempt. A killed worker yields an interrupted attempt with missing byte/time measurements. The journal contains operation categories, timings, counts and object IDs. Clock changes can distort interval timing. Payload sizes omit headers, TLS and GitLab CPU cost.
- **Progress.** Progress lines on stderr work in a terminal and a redirected log. Project starts are numbered against the filtered queue. If group discovery fails after a page, the CLI reports a partial scan and the plan describes the projects already discovered. A parallel scan emits activity updates while projects run. A sequential scan reports activity between requests in long projects. Use `--quiet` to suppress progress while keeping errors and final statistics. `--profile` adds sanitized operation counts and immutable-object statistics.
- **Reuse.** Known Git objects include measured commit and blob identities. Unique downloaded locks count identifiable contents. Reused lookups or downloads count avoided object operations. Batching means the number can differ from HTTP requests saved. Persistent hit rate uses eligible disk lookups. A scan-local inventory hit avoids a disk lookup.
- **Concurrency.** The default limit of one keeps shared-instance load predictable. `--concurrency 2` or `4` overlaps independent projects. The limit applies across branch, job, lock and fallback requests in one invocation. A single project still issues dependent requests sequentially. Separate CLI invocations have independent limits. Large lockfiles increase memory use with each extra worker.
- **Rate limits.** A 429 pauses further admissions across the scan. A short `Retry-After` can be a delay or an HTTP date. Retries are paced and limited. A repeated 429 on a retry or a requested delay over 30 s stops further HTTP attempts and leaves a partial report. Existing in-flight requests can still complete.
- **Transport.** Each HTTP request uses a separate curl process. A process per request isolates response bodies and credentials and is compatible with the supported curl versions. Connections are not pooled across these invocations. Batching saves handshakes as well as requests. GitLab enforces instance-specific query complexity, size and rate limits. Combining many projects into a single query would couple unrelated projects' errors, retry payloads and result sizes. [curl connection reuse](https://everything.curl.dev/cmdline/urls/connreuse.html) · [GitLab GraphQL limits](https://docs.gitlab.com/api/graphql/#limits)

## Offline benchmark

The Python 3 benchmark driver is a development tool. It runs the real Bash CLI in a temporary checkout with a synthetic project catalog and a socket-free curl replacement. Each run has an isolated cache. Warm scenarios prime it before starting the timer. The mock supplies real Git blob checksums, valid locks, synthetic job commits and fixed response latency. The default 24 projects have 96 branch slots and 60 stages. Six projects have TEST only. MAIN and CI share a commit, TEST has a different commit with the same lock, REF and the manual PROD job point to different versions. It measures the complete command and checks exit status, row count, package status, fixture SHA, version, Composer section, CSV row count where requested, and a digest over the ordered evidence rows. Peak concurrency is measured independently in the mock.

```bash
python3 tests/benchmark/run.py --projects 24 --latency-ms 100
python3 tests/benchmark/run.py --projects 1 --latency-ms 100 baseline
```

To repeat the historical comparison, point the current driver at a saved checkout of the reference implementation. The recorded baseline corresponds to development milestone 0.15.0.

```bash
reference=/path/to/saved/itotadori-checkout
python3 tests/benchmark/run.py --checkout "$reference" --projects 24 --latency-ms 100 baseline cold warm rest
```

Timing includes mock process startup, compression simulation, local disk and Bash/jq processing. This fixture has no real TLS, GitLab database, Rails workers or shared-instance load. Re-run with the actual latency and data sizes relevant to the installation.

## Measured results

These measurements compare milestones 0.15.0 (Reference) and 0.16.0 (New). They predate the branch-scoped history lookup. Both sets of results come from completed CLI invocations on macOS ARM64, Python 3.9.6 and jq 1.8.2, with a 100 ms delay per mock request. Times are individual observations including local process overhead on a shared test host. Small timing differences can be noise. The default fixture has three distinct lock contents shared across the catalog. All combined single-package runs returned the same 156 ordered evidence rows and digest `48d14b07aac48643`. Upload/download values count HTTP payload bytes only.

| Combined scan, 24 projects | Reference requests / seconds | New requests / seconds | Measured new peak |
|---|---:|---:|---:|
| GraphQL, cache off, sequential | 108 / 25.104 | 49 / 15.905 | 1 |
| GraphQL, empty cache, sequential | 109 / 27.252 | 49 / 15.996 | 1 |
| GraphQL, warm cache, sequential | 108 / 27.030 | 48 / 16.500 | 1 |
| GraphQL, cache off, limit 2 | — | 49 / 8.793 | 2 |
| GraphQL, cache off, limit 4 | — | 50 / 5.053 | 4 |
| GraphQL, cache off, limit 8 | — | 49 / 3.327 | 8 |
| REST, cache off, sequential | 228 / 43.983 | 162 / 33.952 | 1 |
| REST, cache off, limit 4 | — | 162 / 9.514 | 4 |
| Auto, warm cache, limit 4 | — | 48 / 4.841 | 4 |

For the default combined plan, the reference implementation sent 24 branch queries, 24 job-history queries and 60 separate stage lock queries. The new sequential plan sent 24 combined head/jobs queries, 24 immutable descriptor batches and one content batch. That eliminated 59 of 108 requests (54.6%). Download fell from 50,203 B to 15,222 B (69.7%), upload from 55,080 B to 31,976 B. With concurrent workers, different projects can claim different missing blobs, splitting a single cold payload into two requests. In the warm run, metadata still cost 48 HTTP calls and 14,582 B downloaded. The hit rate alone does not predict scan time.

The corresponding REST plan spent 24 requests resolving IDs, 24 on branch inventory, 24 on jobs and 90 on distinct project/commit lockfiles. The previous scan read 156 locks for the same observations. Group discovery supplying IDs would remove the individual ID lookups and add its own pagination cost.

| Change to the selection, GraphQL limit 1, cache off | Reference requests / seconds | New requests / seconds | Rows |
|---|---:|---:|---:|
| Branches only | 24 / 7.180 | 49 / 14.810 | 96 |
| Stages only | 84 / 18.943 | 49 / 13.188 | 60 |
| Two packages | 108 / 24.612 | 49 / 16.148 | 312 |
| Project information | 108 / 25.719 | 49 / 15.987 | 156 |
| Additional CSV | 108 / 25.174 | 49 / 16.255 | 156 |
| Both report options | 108 / 24.831 | 49 / 16.860 | 156 |
| One project, branches and stages | 5 / 1.474 | 3 / 1.347 | 7 |

**Branch-only GraphQL profile scans regressed on this fixture.** The previous query fetched a mutable branch's head and its file through separate fields in a single request. A concurrent push could associate the wrong content with the displayed SHA. Pinning file reads to the observed commit adds a dependency. This cost also affects installations where every branch has different contents. The combined scan amortizes the dependency across branch and deployment reads. Metadata and CSV formatting remained local in every comparison.

A large-payload check used one project and 35,000 synthetic libraries per lock, producing 2,159,051 bytes per lock. Three such payloads required three individual content requests under the 4 MiB grouping budget. Both versions used five HTTP requests. Compressed download fell from 650,299 B to 279,621 B and wall time from 2.982 s to 2.086 s with zero added latency.

An intermediate run isolated scheduling from request elimination: keeping the old query plan and changing only the worker limit left all 108 HTTP requests. It took 14.627 s at 2 workers, 8.378 s at 4 and 4.665 s at 8. The shorter runtime from overlap alone would still have imposed the original request volume on GitLab.

### Latency and targets

Using the same 24 projects with a **1,248 ms** delay, Reference GraphQL sequential took **148.813 s**. The new sequential scan took **72.533 s** (49 requests) and the four-worker scan took **20.240 s** (50 requests). A warm auto scan at four took **19.157 s** (48 requests). One project took **4.905 s** at this delay because its three requests were dependent. At 100 ms it took **1.347 s**. A complete offline lookup of Webform in a 10,001-package lock took **0.242 s**, compared with **0.342 s** on the reference implementation.

The synthetic cold scan met 60 s with four workers at both latencies. The warm target of 15 s and the single-project target of 3 s were met at 100 ms only. Even ideal scheduling of 48 warm requests at 1.248 s each with four slots consumes 14.976 s before local processing. Further improvement on a high-latency installation requires fewer dependent round trips, particularly for branches alone, or a separately justified increase in concurrency.

```bash
python3 tests/benchmark/run.py --projects 24 --latency-ms 1248 parallel-4 auto-warm
python3 tests/benchmark/run.py --projects 1 --latency-ms 1248 baseline
python3 tests/benchmark/run.py --libraries 10000 local
```

### Different contents in every project

A second fixture assigns each project its own lock contents and commit IDs. Individual projects still have two commits with the same lock. The 24-project plan needs 66 distinct blobs, compared with three in the default fixture. At 100 ms of simulated latency:

| Combined scan | Requests | Seconds | Download / upload |
|---|---:|---:|---:|
| Reference GraphQL, sequential, cache off | 108 | 24.763 | 54,659 / 55,080 B |
| New GraphQL, sequential, cache off | 72 | 23.700 | 32,347 / 44,592 B |
| New GraphQL, limit 4, cache off | 72 | 7.088 | 32,347 / 44,592 B |
| New GraphQL, sequential, warm cache | 48 | 17.999 | 17,177 / 31,392 B |

All four runs returned the same 156 ordered evidence rows and digest `79111c4fa21e562a`. With less shared content, the sequential runtime gain at low latency narrowed to 1.063 s. Batching and reuse still eliminated 36 cold HTTP requests. Verified warm contents eliminated another 24 requests.

```bash
python3 tests/benchmark/run.py --projects 24 --latency-ms 100 --unique-project-locks baseline parallel-4 warm
```

## Verification of milestone 0.16.0

- On macOS ARM64, the milestone checkout passed all **265 checks** with `/bin/bash tests/run.sh` (Bash 3.2.57, jq 1.8.2, both YAML readers available).
- On Ubuntu 22.04, Bash 5.1 and jq 1.6 passed all **265 checks** before the final GraphQL compatibility adjustment. On the milestone checkout, all **29 affected test groups** passed, covering cache, views, object batching and fallback, rate limits, worker interruption, statistics and CLI options. The Linux container had networking disabled.
- `/bin/bash -n` passed for the CLI, shell libraries, tests and curl mock. The CI ShellCheck invocation (`shellcheck -x --severity=warning bin/itotadori tests/run.sh tests/mock-bin/curl`), PO regeneration and comparison of both JSON catalogs, Python benchmark syntax and `git diff --check` passed.

| Area | Files |
|---|---|
| CLI, configuration and progress | `bin/itotadori`, `lib/config.sh`, `lib/progress.sh`, `.env.example` |
| Scheduling, HTTP and statistics | `lib/workers.sh`, `lib/transfer.sh`, `lib/transfer-statistics.awk` |
| Immutable reads, deployment evidence and cache | `lib/views.sh`, `lib/graphql.sh`, `lib/history.sh`, `lib/cache.sh`, `lib/graphql-project.jq`, `lib/graphql-locks.jq`, `lib/view-heads.jq`, `lib/view-locks.jq` |
| Translations | `po/de.po`, `lib/locales/de.json`, `lib/locales/en.json` |
| Regressions and benchmarks | `tests/run.sh`, `tests/views.sh`, `tests/fixtures/graphql.jq`, `tests/mock-bin/curl`, `tests/object-reuse.sh`, `tests/perf-stats.sh`, `tests/workers.sh`, `tests/performance-options.sh`, `tests/benchmark/curl`, `tests/benchmark/run.py` |
| Documentation | `README.md`, `LIESMICH.md`, `docs/setup.md`, `docs/gitlab.md`, `docs/performance.md`, `CHANGELOG.md`, `ROADMAP.md` |

Existing JSON/YAML catalogs, report columns, deployment configuration and exit-code meanings are preserved. There are no new production runtime dependencies. The cache defaults and the private configuration are independent of these new CLI options.

For the first run on a shared installation, compare completed scans at limits one and two, with the same view and cache state. Use the per-operation profile to distinguish expensive job-history pagination from lock lookups. Compare 429 responses, P95 latency, downloaded bytes and administrator-side service metrics before considering four. The mocks do not measure Rails/Gitaly CPU, database load, TLS handshakes or other users' traffic.
