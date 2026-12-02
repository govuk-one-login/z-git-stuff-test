# Scripts

Helper scripts for the repository's tooling and GitHub setup. They are Bash scripts, tested on Linux.

| Script | What it is for | Used by |
| ------ | -------------- | ------- |
| [`reposettings.sh`](reposettings.sh) | Applies the recommended GitHub repository settings with the GitHub CLI. | You, once per repository (and after changes to the workflows' job names). |
| [`shellcheck-wrapper.sh`](shellcheck-wrapper.sh) | Makes an empty `shellcheck --format=json` output valid JSON, so `actionlint` and `jactionlint` accept it. | The `actionlint` and `jactionlint` hooks in [`.pre-commit-config.yaml`](../../.pre-commit-config.yaml). |

- [`reposettings.sh`](#reposettingssh)
  - [Requirements](#requirements)
  - [Usage](#usage)
  - [The settings](#the-settings)
  - [Options and environment variables](#options-and-environment-variables)
  - [Behaviour and safety](#behaviour-and-safety)
  - [Limits of your GitHub plan](#limits-of-your-github-plan)
- [`shellcheck-wrapper.sh`](#shellcheck-wrappersh)
- [Tests](#tests)

## `reposettings.sh`

Some of the repository's protections live on GitHub, not in its files: who may run workflows from forks, what the
default token can do, which checks gate a merge. This script applies them through GitHub's API, so they can be reviewed,
repeated and kept in step with the workflows. The recommendations and their background are in
[`.github/workflows/README.md`](../workflows/README.md#repository-settings-to-enable). Every setting is also explained in
a comment next to the code that applies it.

The script uses `gh repo edit` where the GitHub CLI has a flag for a setting, and falls back to `gh api` (the REST API)
otherwise. `gh` has no command for Actions permissions or branch protection, so most settings go through `gh api`.

### Requirements

- The [GitHub CLI](https://cli.github.com) (`gh`), logged in with `gh auth login`.
- **ADMIN** permission on the repository. The script stops with exit code 3 if you have less.

### Usage

```bash
.github/scripts/reposettings.sh --dry-run     # show the plan and the commands, change nothing
.github/scripts/reposettings.sh               # show the plan, ask for confirmation, apply
.github/scripts/reposettings.sh --yes --solo  # no questions; single-maintainer preset
.github/scripts/reposettings.sh -R owner/repo --skip branch-protection,code-security
```

Run it with `--dry-run` first. By default it works on the repository of the current directory and protects that
repository's default branch.

### The settings

Each setting is a section of the script. Use the section name with `--skip`.

| Section | Setting on GitHub | Value | How it is applied |
| ------- | ----------------- | ----- | ----------------- |
| `fork-approval` | Settings > Actions > General > Fork pull request workflows | A maintainer must approve the workflow runs of every pull request from an outside collaborator. | `gh api`, `PUT .../actions/permissions/fork-pr-contributor-approval` |
| `workflow-permissions` | Settings > Actions > General > Workflow permissions | The default `GITHUB_TOKEN` is read-only, and Actions cannot create or approve pull requests. | `gh api`, `PUT .../actions/permissions/workflow` |
| `sha-pinning` | Settings > Actions > General > Actions permissions | Actions must be pinned to a full-length commit SHA. The current `allowed_actions` value is read first and sent back unchanged. | `gh api`, `PUT .../actions/permissions` |
| `branch-protection` | Settings > Branches > branch protection rule | A pull request with an approving review, review by code owners, stale reviews dismissed, the five required status checks passing with the branch up to date, rules applied to administrators too, no force pushes, no deletion. | `gh api`, `PUT .../branches/{branch}/protection` |
| `code-security` | Settings > Code security | Dependabot alerts, secret scanning and push protection. | `gh api` for the alerts; `gh repo edit --enable-secret-scanning --enable-secret-scanning-push-protection` if your `gh` has those flags, otherwise `gh api` |

The required status checks are the job names of the workflows in [`.github/workflows`](../workflows):

- `prek (pre-commit hooks)`
- `pytest (Python 3.14)`
- `actionlint (workflow linter)`
- `jactionlint (workflow security and policy linter)`
- `pinact (actions pinned to SHAs)`

A test checks that this list equals the job names in the workflow files, so renaming a job without updating the script
fails the test suite.

### Options and environment variables

| Option | Meaning |
| ------ | ------- |
| `-R`, `--repo OWNER/REPO` | Repository to change (default: the repository of the current directory). |
| `-b`, `--branch NAME` | Branch to protect (default: the repository's default branch). |
| `-n`, `--dry-run` | Print what would be done and change nothing. |
| `-y`, `--yes` | Do not ask for confirmation. Required when the script is not run from a terminal. |
| `--solo` | Single-maintainer preset: require no approving review and no code owner review. |
| `--skip LIST` | Comma separated sections to leave alone. |
| `-h`, `--help` | Show the usage text. |

| Variable | Meaning | Default |
| -------- | ------- | ------- |
| `REQUIRED_CHECKS` | Status checks required before merging, separated by `\|`. | The five checks above. |
| `FORK_APPROVAL` | Fork pull request approval policy: `first_time_contributors_new_to_github`, `first_time_contributors` or `all_external_contributors`. | `all_external_contributors` |
| `UP_TO_DATE` | Require branches to be up to date before merging (`true` or `false`). | `true` |
| `GH` | The `gh` command to run. | `gh` |

**About `--solo`.** The repository lists one code owner in [`CODEOWNERS`](../CODEOWNERS). A code owner cannot approve
their own pull request, so with a single maintainer the requirements "one approving review" and "review from code
owners" would block every merge. `--solo` keeps everything else: a pull request is still required, the status checks must
pass, and administrators are not exempt.

Exit codes: `0` everything applied (or a dry run), `1` at least one setting failed, `2` bad usage, `3` a prerequisite is
missing (`gh` not installed or not logged in, or no ADMIN permission).

### Behaviour and safety

- **Plan first.** The script prints the repository, the branch and the settings, then asks `Apply these settings to
  OWNER/REPO? [y/N]`. Anything but `y` changes nothing.
- **Dry run.** `--dry-run` prints every command it would run and changes nothing. The read-only calls (who you are, the
  repository's details, the current Actions permissions) still run.
- **Independent settings.** A setting that fails is reported with GitHub's error message, counted, and the remaining
  settings are still applied. Some need a paid plan or an organisation policy.
- **Repeatable.** All calls set a value, so running the script again is harmless.
- **Not a backup.** The script does not record the previous values. Before the first run, look at the current settings
  under **Settings** if you want to be able to restore them.

### Limits of your GitHub plan

- Classic **branch protection** on a **private** repository needs a paid GitHub plan. Otherwise GitHub answers 403 and
  that step is reported as failed.
- **Secret scanning** and **push protection** on a **private** repository need GitHub Secret Protection (paid).
  Otherwise GitHub answers 422 and that step is reported as failed. They are free for public repositories.
- The script uses classic branch protection. GitHub's newer rulesets can express the same rules; they are not used here
  because a single, idempotent call per branch is simpler to reason about.

## `shellcheck-wrapper.sh`

[`actionlint`](https://github.com/rhysd/actionlint) and [`jactionlint`](https://github.com/jdx/jactionlint) check the
`run:` steps of workflows by calling `shellcheck --format=json` and reading its output. Some `shellcheck` builds print
nothing at all when they find nothing, and both linters then stop with:

```text
could not parse JSON output from shellcheck: unexpected end of JSON input
```

The wrapper runs the real `shellcheck` with the same arguments and, only when JSON output was requested and came back
empty, prints the valid "no findings" document instead:

| Requested format | Empty output becomes |
| ---------------- | -------------------- |
| `--format=json` (also `--format json`, `-f json`, `-fjson`) | `[]` |
| `--format=json1` | `{"comments":[]}` |

These are the documents `shellcheck` itself prints when it has no findings. A bare `{}` would not work: both linters
read `--format=json` output as a list and reject an object with `cannot unmarshal object into Go value of type []...`.

Everything else passes through unchanged: other formats, non-empty output, standard input, standard error and the exit
status (`shellcheck` exits non-zero when it reports findings, which is a result, not an error).

It is wired into the hooks in [`.pre-commit-config.yaml`](../../.pre-commit-config.yaml):

```yaml
- id: actionlint
  args: [-shellcheck, .github/scripts/shellcheck-wrapper.sh]
  additional_dependencies: [shellcheck-py==0.11.0.1]   # actionlint-py ships no shellcheck

- id: jactionlint-shellcheck
  args: [--shellcheck=.github/scripts/shellcheck-wrapper.sh]   # finds the shellcheck bundled with this hook
```

| Environment variable | Meaning | Default |
| -------------------- | ------- | ------- |
| `SHELLCHECK_REAL` | Command or path of the real `shellcheck`. | `shellcheck` |

If no `shellcheck` can be found, the wrapper exits with code 127 and a message on standard error.

## Tests

Neither script needs network access or a GitHub account to be tested. Both are covered by tests that run them against
stand-ins for `gh` and `shellcheck`:

```bash
pytest tests/test_reposettings.py tests/test_shellcheck_wrapper.py
```

Three of the wrapper tests need a real `shellcheck` or `actionlint` on the `PATH` and are skipped without them. The
pytest workflow runs without those tools, so it skips them too.
