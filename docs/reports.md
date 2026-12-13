# Package reports

## Package selection

`scan` reads both `packages` and `packages-dev`. With no package option, it selects packages of type `drupal-module`. A Composer package can contain several Drupal modules. An explicit package name selects an exact match of any type.

```bash
./bin/itotadori scan --package drupal/token,drupal/admin_toolbar
./bin/itotadori scan --package drupal/token --package drupal/admin_toolbar
```

The two commands select the same packages. To test offline, add `--file ./tests/fixtures/composer.lock`. For a reusable list, set `ITOTADORI_PACKAGES` in the environment or checkout's `.env`. A quoted multiline value or a comma-separated list works. Enable it with `--env-package-list` and optionally add more `--package` arguments. Duplicate names are removed and every filter uses the same downloaded locks. Local scans only need the configured list when you explicitly request it.

In the legacy matrix, an unfiltered GitLab table uses the union of discovered module packages across the selected projects. An explicit selection of two packages across 25 projects normally yields 50 rows, including missing packages. Use `--only-present` for rows with a confirmed hit. JSON defaults to hits only. Use `--format json --include-missing` for the full selection.

## Composer version constraints

```bash
./bin/itotadori scan --file tests/fixtures/composer.lock --package 'drupal/token:<1.16.0'
./bin/itotadori scan --package drupal/token --constraint '<1.16.0'
```

A per-package expression takes precedence over `--constraint`, which applies to every other selected package. With no package selection, the global constraint applies to all discovered Drupal module packages. Quote expressions to protect shell operators. [Composer version rules](https://getcomposer.org/doc/articles/versions.md)

| Expression | Matching range |
|---|---|
| `1.15.0`, `!=1.15.0` | Exact version or its exclusion. Comparisons also support `<`, `<=`, `>` and `>=` |
| `^1.15.0`, `^0.2.3` | Compatible versions within 1.x or 0.2.x respectively |
| `~1.15.0`, `1.15.*` | The 1.15 series |
| `1.15 - 1.17` | The 1.15 through 1.17 series, inclusive |
| `>=1.15 <1.16 \|\| ^2` | Both comparisons on the left, or the alternative on the right. Commas also mean AND |
| `dev-main`, `*` | A named branch, or any valid locked version including named branches |

Composer includes `1.16.0-beta1` in `>=1.16`. Use `<1.16.0-stable` to find versions before the final release. The report preserves the original lockfile string. Constraints can also be saved in the package list.

```dotenv
ITOTADORI_PACKAGES="
drupal/token:>=1.15, <1.16 || ^2
drupal/admin_toolbar
"
```

In the legacy matrix, one matching branch qualifies a row and the other branches remain visible for comparison. `--include-missing` also shows out-of-range, absent and unknown results. A fallback stage uses its source branch's result. Confirmed PROD uses the reference stage's result. Constraint evaluation is local and adds no API requests.

## Branches and stages

**Selecting the primary branch.** Set `branches: [main]` in a builders profile to cover repositories using either `main` or `master`. To select that branch in a scan, use `--branches main` or `ITOTADORI_BRANCH_FILTER=main`. Itotadori prefers `main` and uses `master` when the branch inventory confirms that `main` is absent. For uppercase names, configure `MAIN` to cover `MASTER`. Listing both names in the profile requests two separate branches. Each deployment stage uses its exact configured `source_branch`.

In a profile report a **branch** reads the root lockfile at the branch head. A **stage** reads the lockfile at the commit of the most recently finished successful job matching a configured job name and its source branch. This assumes the job deploys its own pipeline commit. A manual job that is still waiting does not advance the stage. A newer failed attempt leaves the previous successful version visible. GitLab Environments and dedicated production branches are optional.

For example, a team can configure these four stages. The trigger describes how GitLab starts the job. Each stage in the builders file names its source branch and one or more deployment jobs. [JSON and YAML configuration examples](setup.md#multiple-job-names-per-stage)

| Stage | `source_branch` | `job` | GitLab trigger |
|---|---|---|---|
| CI | main | deploy-example-ci | Automatic |
| TEST | test | deploy-example-test | Automatic |
| REF | ref | deploy-example-ref | Automatic |
| PROD | ref | `["deploy-production", "deploy-prod"]` | Manual |

A successful REF job can report Webform 6.3.3 while PROD still shows 6.3.1. A manual deployment of an older pipeline can also finish last. The stage scan selects each job independently by completion time and reads its pipeline commit. Its evidence is limited to jobs visible to the token and assumes the job deploys that commit. Deployments performed elsewhere and Drupal module activation need separate evidence.

For an externally operated site, use a profile containing only CI and TEST. For a site with TEST, REF and PROD, omit CI from its stage map or remove inherited CI with `"stages":{"CI":null}` in its project entry. An external site can keep a `ref` branch in its branch list and limit its stage map to CI and TEST. A branch named `ref` or `prod` never creates a stage. Other teams can explicitly configure `prod` as a source branch if their pipeline runs there.

For example, this project inherits its CI and TEST jobs and explicitly excludes both REF and PROD deployments. It still scans the `ref` branch in branch reports:

```json
{
  "projects": {
    "Example City (External)": {
      "branches": ["main", "test", "ref"],
      "stages": {"REF": null, "PROD": null}
    }
  }
}
```

A project can start with CI deploying from `main` and switch CI to `ci` when its dedicated CI branch is in use. When the PROD release job also moves from `ref` to a pipeline on `main`, the following project override updates both sources and inherits the shared job names:

```json
{
  "projects": {
    "Example City (Portal)": {
      "stages": {
        "CI":   {"source_branch": "ci"},
        "PROD": {"source_branch": "main"}
      }
    }
  }
}
```

Set each source when its pipeline moves. After a source change, the stage scan considers only jobs from the newly configured branch. Until a matching job there succeeds, it reports `no_deployment`. A new commit on `main` becomes evidence for PROD only when the configured job deploys it successfully. If a job on `ref` checks out a different `main` commit during its script, its pipeline SHA identifies only the `ref` commit. Itotadori cannot infer the separately checked-out SHA from that job record.

With an explicit package, `--format json --include-missing` exposes the following outcomes:

| Observation | Meaning |
|---|---|
| Stage counted as unconfigured on stderr | The project has no mapping for the requested stage. It contributes no row for that stage. |
| `no_deployment` | Job history was readable but contained no matching completed success. |
| `unknown` with an error on stderr | The job or repository evidence could not be read reliably. The scan exits with code 1. |
| `missing_lock` | The deployed commit was identified and its root lockfile was absent. |
| `missing_package` | The lockfile was readable and lacked the selected package. |

```bash
./bin/itotadori scan --view branches --branches ci,test --package drupal/token
./bin/itotadori scan --view stages --stages TEST,PROD --package drupal/token
./bin/itotadori scan --view all --branches test --stages TEST --package drupal/token
```

- **Defaults.** The example sets `ITOTADORI_VIEW=all` and lists default branches in `ITOTADORI_BRANCHES`. Set `ITOTADORI_BRANCH_FILTER=main,test,ref` to keep only those branches from each effective project list. For the example `EXTERNAL` projects, this keeps the configured `main` and `test` branches. The branch row records whether `main` resolved to `main` or `master`. An explicit `--branches` overrides the environment filter. An empty filter allows all branches in the effective list. Stage-only scans ignore the environment branch filter. Use `ITOTADORI_STAGES=TEST,PROD` for a recurring stage selection. Omit the selection for all configured stages. With a profile catalog and no view or filter, the CLI defaults to branches. A command option overrides the corresponding environment or `.env` value.
- **Profiles.** Define shared stage names under `stages` in the builders catalog, each with a literal `source_branch`. The `job` field accepts one exact name or a non-empty list such as `["deploy-production", "deploy-prod"]`. Use a single `job` key per stage in both JSON and YAML. For example, the JSON field is `"job": ["deploy-production", "deploy-prod"]`. Matching is case-sensitive. All listed names identify deployments of the same stage. List order gives no priority. A project can override the list by setting its stage’s `job` field. A named profile may replace the whole branch list, stage map, or both. Omitted sections inherit the defaults. Assign profiles under `projects` using the exact manifest key. Both example projects use `EXTERNAL`. City Portal overrides its branch list and the source of its CI job. Other projects inherit the shared settings automatically. [Complete example](../config/examples/builders.json)
- **Exceptions.** A project’s `branches` array replaces its branch list. Its `stages` entries override individual fields after profile selection. For example, `{"stages":{"PROD":{"job":"publish-live"}}}` keeps the inherited source branch. Set an individual stage to `null` to remove it. A profile containing only CI and TEST already excludes PROD.
- **Selection and cost.** Branch filters select from the effective project list. A requested stage absent from a profile is counted on stderr. With only PROD requested, a catalog project that has no PROD needs zero GitLab requests. Discovering projects by group can still require pagination. Selected stages share the job history scan and one lock read per distinct successful deployment commit per project. The job history can span many pages.
- **Output.** One row represents one package on one branch or stage. JSON identifies `kind`, `name`, `branch`, `sha` and `status`. Stage records also carry the configured `job`, successful `job_id` and latest matching attempt status. Use `--include-missing` to show configured stages without a successful deployment in JSON. Version filters apply per row. Module activation and deployments outside the configured job require separate evidence.

## Legacy branch matrix

Configurations using the previous branch-to-column mappings retain the matrix when no profile, view or view filter is selected. Its optional production check is described below.

When adapting an existing configuration, replace its branch list, optional branches and stage mappings together. Branch names are case-sensitive. If no branch settings are supplied, the CLI uses `main,ci,test,ref` with columns MAIN, CI, TEST and REF and an optional `ci` branch. In either profile, MAIN can resolve to `master` when a complete branch listing confirms that `main` is absent. Configuring both names creates separate columns. The uppercase pair `MAIN` and `MASTER` follows the same rule.

| Table value | Meaning |
|---|---|
| A version | Value recorded in the lockfile on that branch |
| `n/a` | The lockfile was readable and the package was absent |
| `Branch fehlt` / `Lockdatei fehlt` | The branch or its root lockfile was missing |
| `unbekannt` | The version could not be determined, for example after an access error |

## Verify production

These settings apply to the legacy matrix and its production evidence check.

Set `ITOTADORI_VERIFY_PROD=true` to add the PROD column. The **last configured branch** is its source (`release` in the example profile). A separate production branch is unnecessary. The check is read-only and compares the full commit ID and branch with GitLab's evidence.

- With an empty `ITOTADORI_PROD_ENVIRONMENT`, the latest source-branch pipeline must contain exactly one matching job name and that job must succeed. The example uses `deploy-production`. A project's `jobs` list in the builder catalog takes precedence over shared `jobs`, then the older `ITOTADORI_PROD_JOB` setting and finally the built-in job `build-deploy-prod`.
- Set `ITOTADORI_PROD_ENVIRONMENT=production` if the job records deployments to that GitLab environment. Both the latest created deployment and its matching job must have succeeded.

| PROD label | Interpretation |
|---|---|
| `wie RELEASE` | GitLab confirms a deployment of the scanned reference commit. A renamed source stage appears under its configured name |
| `Job mehrdeutig` | Multiple allowed job names matched the pipeline. Choose the correct name in that project's builder entry |
| `manuell offen`, `wartet`, `läuft` | Awaiting manual action, pending or running |
| `fehlgeschlagen`, `abgebrochen`, `übersprungen` | Failed, canceled or skipped |
| `anderer Commit`, `anderer Branch`, `Tag statt Branch` | The evidence identifies a different commit, branch or a tag |
| `keine Pipeline`, `Job fehlt`, `Environment fehlt`, `kein Deployment` | GitLab returned no corresponding record |
| `nicht prüfbar`, `Quellbranch fehlt`, `Lockdatei fehlt` | The required source was unavailable |
| `kein Zugriff`, `Netzwerkfehler`, `Prüffehler` | Access, network or verification error |
| `nicht bestätigt`, `API nicht unterstützt` | Inconclusive evidence or an unsupported API query |

A green pipeline can still have a manual PROD job waiting for someone to press Play. For links to the specific job and earlier successes, use the [project diagnosis](gitlab.md#diagnose-one-project). Changes on the live site or rollbacks outside this workflow are beyond the scope of GitLab's evidence.

## JSON and exit codes

Tables are the default. `--format json` writes a stable array sorted by source and package to stdout. A successful scan without hits produces `[]` by default. Progress, diagnostics and statistics go to stderr.

| JSON field | Meaning |
|---|---|
| `source`, `package` | File path or full GitLab project path, and exact Composer package name |
| `version`, `composer_section` | Original lockfile version and either `packages` or `packages-dev`. Local hits carry these directly |
| `stages` | Legacy matrix columns with actual `branch` and `status` of `ok`, `missing_package`, `missing_lock`, `missing_branch` or `unknown`. Hits carry version and section. A fallback has `same_as` |
| `stages.PROD` | A confirmed deployment in the example profile has `{"status":"ok","same_as":"RELEASE"}`. Otherwise check `reason`, e.g. `manual`, `different_commit` or `no_job` |
| `constraint`, `constraint_status` | Expression and outcome of a version filter. Status is `match`, `no_match`, `absent` or `unknown` and is also recorded per GitLab column |

A missing local package returned with `--include-missing` carries `status: "missing_package"`. A pending or unsuccessful deployment job is a valid result. An API error can produce a partial report alongside a nonzero exit code.

| Exit code | Meaning |
|---|---|
| `0` | Completed successfully, including a search with no matches |
| `1` | Failed or incomplete. Examples include an unreadable project, missing required branch, invalid lockfile, unevaluable version or content budget limit. Confirmed results are still returned |
| `2` | Usage, setup or configuration error, such as a missing dependency or token, an invalid constraint or conflicting flags |

## Export to Excel

```bash
./bin/itotadori scan --package drupal/core --with-csv
./bin/itotadori scan --package drupal/core --csv-only > core.csv
```

`--with-csv` replaces `itotadori.csv` in the working directory and preserves the normal stdout report. It also works with `--format json`. `--csv-only` sends the CSV to stdout. Both work with local and GitLab scans and reuse the same filtered rows, metadata and stage columns. Check the exit code before treating an export as complete.

The file uses a semicolon delimiter, UTF-8 BOM and CRLF line endings. Formula-like cells receive a leading apostrophe. To preserve short versions such as `1.15`, import via Excel's **Data → From Text/CSV**, select **Semicolon**, and set the version columns to **Text**.
