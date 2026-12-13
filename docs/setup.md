# Setup and project catalogs

Run the examples from the root of the Itotadori checkout. [English quick start](../README.md) · [Deutscher Einstieg](../LIESMICH.md)

## Requirements

| Operation | Required tools on Ubuntu or macOS |
|---|---|
| Read a local lockfile or JSON catalog | Bash 3.2+, jq 1.6+, standard utilities including `dirname`, `readlink`, `cat`, `mktemp` and `rm` |
| Read from GitLab | Also curl 7.55.0+ (token header via stdin), `awk`, `wc` and `mv` |
| Cache lockfiles | Also `mkdir`, `chmod`, `cp`, and either `sha1sum` and `sha256sum` or `shasum` |
| Search filenames or content | `grep` for names. Content search also uses `iconv`, `tr`, `cmp` and the checksum tools above |
| Read or convert YAML catalogs | Ruby 2.6+ with Psych and JSON, or Python 3 with PyYAML |

On Ubuntu run `sudo apt install bash jq curl`. Ubuntu supplies the checksum tools in `coreutils` and the optional Python YAML parser in `python3-yaml`. On macOS, install jq with `brew install jq` if needed. JSON catalogs and Composer version comparisons run without PHP, Composer or a YAML parser.

Keep `bin/itotadori`, `VERSION` and `lib/` together. Run `./bin/itotadori --version` to check the installation or `./bin/itotadori scan --help` for command help. To invoke the CLI from other projects, run `export PATH="$PWD/bin:$PATH"` in the checkout. VS Code users can open [Itotadori.code-workspace](../Itotadori.code-workspace).

## Language

Use `./bin/itotadori --lang en scan --file tests/fixtures/composer.lock` or place `--lang de` after the subcommand. The option takes precedence over `ITOTADORI_LANG` in the environment, then the checkout’s `.env`. With no explicit language, Itotadori uses `LC_ALL`, then `LC_MESSAGES`, then `LANG`. German locales such as `de_DE.UTF-8` select German. Other locales use English.

Help, human-readable reports, CSV headings, statistics and CLI diagnostics use the selected language. JSON keys, exit codes, configured names and locked versions are stable across languages. Commands can use the bundled catalogs without gettext or Python.

To update translations, edit `po/de.po`. Each entry has a stable context, an English source message and a German translation. Preserve placeholders and their order. From the repository root, run `python3 scripts/build-locales.py` with GNU gettext installed and include both generated files under `lib/locales/` in the change. CI checks the generated files on Linux and macOS.

## Select projects

Create the private configuration with `(umask 077; cp -n .env.example .env)` and edit the copy. Git ignores it. Itotadori reads the file next to the executable's checkout even when invoked via `PATH`. Start with these fields from the [template](../.env.example).

| Field | Value |
|---|---|
| `GITLAB_URL` | HTTPS base URL, e.g. `https://gitlab.example.org` |
| `GITLAB_TOKEN` | A token with `read_api` and read access to the repositories. PROD verification also needs access to jobs and pipelines or deployments |
| `GITLAB_GROUP` | Group path. With an empty project selection, scans cover readable projects in this group and its subgroups |
| `GITLAB_PROJECTS` | Optional project list or catalog path. Short names use the group as their namespace. Full project paths work without a group |

For a list, replace the existing `GITLAB_PROJECTS=` entry. One pair of quotes encloses all lines. A comma-separated list also works.

```dotenv
GITLAB_PROJECTS="
team/portal
team/web/intranet
other-team/website
"
```

Configuration uses `NAME=value`, with optional single or double quotes and `#` comment lines. An explicit CLI option takes precedence over an environment variable, which takes precedence over the checkout's `.env`. For example, `./bin/itotadori scan --group team --package drupal/token` selects the whole group for one run, even with a configured list. When switching instances with `--gitlab-url`, supply that instance's token in the environment.

## Project catalogs

Try the supplied manifest offline in a fresh checkout. To create personal copies of the four JSON files, run the second command. Existing files are preserved.

```bash
GITLAB_PROJECTS=./config/examples/projects.json ./bin/itotadori projects
cp -n config/examples/*.json config/
```

| File | Contents |
|---|---|
| [projects.json](../config/examples/projects.json) | Under `projects`, use one key per project, such as `Example City (Intranet)`. Set the GitLab `path` once. Optional fields include `code`, `priority` and `status` |
| [team_members.json](../config/examples/team_members.json) | Define people once under `members`. For each project key, assign their IDs to `referent`, `team_lead`, `developers` or `substitutes` |
| [clients.json](../config/examples/clients.json) | Under `clients`, use the client name from the project key. The optional `contact` applies to that client's projects |
| [builders.json](../config/examples/builders.json) | Define shared stages and named profiles. Assign a profile to a project by its complete catalog key. [Selection rules](reports.md#branches-and-stages) |

Use the same complete project key in every project mapping, including both names when client and project have identical names. Only the project manifest entry is required for each project. Configure the files individually in `.env`.

```dotenv
GITLAB_PROJECTS=./config/projects.json
ITOTADORI_TEAM_MEMBERS_FILE=./config/team_members.json
ITOTADORI_CLIENTS_FILE=./config/clients.json
ITOTADORI_BUILDERS_FILE=./config/builders.json
```

Each path has independent precedence. For example, `ITOTADORI_CLIENTS_FILE=./config/clients-test.json ./bin/itotadori projects` overrides just the client file for one run. If a companion path is empty or unset, the matching entry under `files` in the manifest supplies its default. Paths set by variables are relative to the checkout. Paths under `files` are relative to the manifest. Absolute paths work in either place.

For group discovery, leave `GITLAB_PROJECTS` empty and set `GITLAB_GROUP` and `ITOTADORI_BUILDERS_FILE`. The top-level `stages` and their jobs apply to all discovered projects. An explicit builders path also works with an inline project list. Named profile assignments and project overrides require a project manifest to resolve client/project keys.

### Multiple job names per stage

Set `source_branch` to the branch that runs the deployment pipeline. The `job` field accepts one exact name or a non-empty list of alternative names for the same deployment. In these equivalent builders files most sites use either name on `release`. A project with its own deployment process overrides just the list and inherits the source branch.

```json
{
  "stages": {
    "PROD": {"source_branch": "release", "job": ["deploy-production", "deploy-prod"]}
  },
  "projects": {
    "Example City (City Portal)": {
      "stages": {"PROD": {"job": ["publish-portal", "release-portal"]}}
    }
  }
}
```

```yaml
stages:
  PROD:
    source_branch: release
    job: [deploy-production, deploy-prod]
projects:
  "Example City (City Portal)":
    stages:
      PROD:
        job: [publish-portal, release-portal]
```

Write the `job` key once. Repeating the key creates an invalid catalog. A project override replaces the entire list for that stage. For example, a successful `release-portal` job can establish PROD for City Portal even if that project has never used `publish-portal`. The shipped templates include a shared PROD job list and a `EXTERNAL` profile that omits PROD. [JSON template](../config/examples/builders.json) · [YAML template](../config/examples/builders.yml)

Set the **entire stage** to null to leave it unconfigured. This applies to shared stages and profile stage maps. In a project override it also removes an inherited stage. A profile containing only CI and TEST already excludes REF and PROD.

### External projects with different CI branches

The shipped `EXTERNAL` profile covers sites that deploy CI and TEST locally. Their production environments are operated elsewhere.

| Project | Configured branches | Actual primary branch in the example | CI deployment job |
|---|---|---|---|
| Example City (Intranet) | `main`, `ci`, `test` | `main` | `deploy-ci` on `ci` |
| Example City (City Portal) | `main`, `test` | `master` | `deploy-ci` on `master` |

For a branch scan, the single entry `main` also covers `master` if branch discovery establishes that `main` is absent. Listing both names explicitly requests two separate branches. Use the actual spelling from GitLab, including case (`MAIN` falls back to `MASTER`). The branch filter applies to the configured name.

For a stage scan, `source_branch` is one exact pipeline branch. City Portal sets `projects["Example City (City Portal)"].stages.CI.source_branch` to `master` and inherits the CI job name. The Intranet uses the profile’s `ci` source. A branch filter can hide the `ci` branch row while a selected CI stage still reads deployment evidence from `ci`. [Full JSON example](../config/examples/builders.json) · [Equivalent YAML](../config/examples/builders.yml)

Verify joins offline with `./bin/itotadori projects`. Catalog validation reports missing files, duplicate keys or paths, unknown project or person references, and invalid field types before a scan contacts GitLab.

## Package scan performance settings

Set `ITOTADORI_API_CONCURRENCY=1` for sequential scans (default). Use an integer up to 8. The value in the process environment overrides the checkout’s `.env`; `scan --concurrency N` overrides both. `--profile` writes timing, request and object statistics to stderr. `--quiet` hides progress messages. Local lockfile scans need neither GitLab nor a cache. [Performance audit and reproducible benchmark](performance.md)

## Project filters and inline metadata

```bash
./bin/itotadori projects --client 'Example City'
./bin/itotadori projects --developer 'Sam West' --format json
./bin/itotadori scan --package drupal/token --priority hoch --with-project-info
```

The client, priority and developer filters compare whole, case-sensitive values. Different filters must all match. Repeating a filter allows any of its values. `--developer` checks the names in `developers`. Use the values from your catalog. The shipped priority example uses `hoch`.

With an inline project list, you can alternatively set `ITOTADORI_PROJECT_INFO` to a JSON array in single quotes. Each entry requires a unique `path`. Optional fields include `code`, `name`, `client`, `priority`, `status`, the single names `referent` and `team_lead`, and the name arrays `developers` and `substitutes`.

`projects` lists the explicit selection, including entries without metadata. With a group alone it lists locally known paths in that group. With neither it lists all locally known paths. For `scan`, `find` and `grep`, filters narrow an explicit project list before GitLab requests. With group discovery, only matching visible projects receive repository requests. Client and team member names stay local. `scan --with-project-info` adds table columns and a JSON `project_info` field (null for missing metadata). Local file scans have no associated project.

## YAML catalogs

To use YAML directly, copy the four templates with `cp -n config/examples/*.yml config/` and set `GITLAB_PROJECTS=./config/projects.yml`. Its `files` entries point to the other three YAML files. If you have explicit companion paths in your environment or `.env`, change their extensions too. Run `./bin/itotadori projects` to validate the catalog offline.

Either parser is sufficient. Check the Python interpreter on the CLI’s PATH with `python3 -c 'import yaml; print(yaml.__version__)'`. On Ubuntu, `sudo apt install python3-yaml` provides it for system Python. Alternatively, check Ruby with `ruby -rpsych -rjson -e 'puts Psych::VERSION'`. JSON works with the existing jq dependency alone.

## Convert YAML catalogs

```bash
./bin/itotadori convert-yaml ./config/projects.yml ./config/team_members.yml ./config/clients.yml ./config/builders.yml
```

Conversion runs offline with either supported YAML parser. It accepts `.yml` and `.yaml`, preserves source files and text codes such as `001`, adjusts manifest references and refuses to overwrite an existing JSON file. YAML comments are omitted. Change the four extensions in your `.env` and run `./bin/itotadori projects` to verify the result. Existing YAML catalogs can also be read directly with a parser installed.
