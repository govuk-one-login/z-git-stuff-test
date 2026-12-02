# GitHub Actions workflows

Five workflows check every change to this repository. They run on pull requests (before merge) and on `main` (after
merge), and none of them needs a secret.

- [GitHub Actions workflows](#github-actions-workflows)
  - [The workflows](#the-workflows)
  - [When they run, and which code they run](#when-they-run-and-which-code-they-run)
  - [Security model](#security-model)
  - [Repository settings to enable](#repository-settings-to-enable)
  - [Known gaps and optional hardening](#known-gaps-and-optional-hardening)
  - [Maintaining the workflows](#maintaining-the-workflows)

## The workflows

| File | Status check name | What it does |
| ---- | ----------------- | ------------ |
| [`prek.yml`](prek.yml) | `prek (pre-commit hooks)` | Runs the hooks in [`.pre-commit-config.yaml`](../../.pre-commit-config.yaml) on all files with [prek](https://github.com/j178/prek). |
| [`actionlint.yml`](actionlint.yml) | `actionlint (workflow linter)` | Lints the workflow files with [actionlint](https://github.com/rhysd/actionlint), including `shellcheck` on `run:` steps. |
| [`jactionlint.yml`](jactionlint.yml) | `jactionlint (workflow security and policy linter)` | Checks the workflows and `dependabot.yml` with [jactionlint](https://github.com/jdx/jactionlint): script injection, token permissions, unpinned actions, missing timeouts. |

Notes on individual workflows:

- **`prek.yml`** skips the local `pytest` hook (`SKIP: pytest`), because `pytest.yml` runs the tests. It passes no token
  to the step and sets `ZIZMOR_OFFLINE`, so the `zizmor` hook runs its offline audits only. The hooks come from the
  pull request's own `.pre-commit-config.yaml`, which means they are code the PR author controls.
- **`pytest.yml`** uses `--locked`, so the job fails if `pyproject.toml` and `uv.lock` disagree. A pull request cannot
  change a dependency without a visible change to `uv.lock`.
- **`actionlint.yml`** and the `actionlint` / `jactionlint` pre-commit hooks overlap on purpose: the workflow gives a
  separate named check for branch protection, and the hooks give the same feedback locally. The hooks call shellcheck
  through [`.github/scripts/shellcheck-wrapper.sh`](../scripts/shellcheck-wrapper.sh), which turns an empty shellcheck
  JSON output into valid empty JSON.
- **To repair a `pinact` failure**, run `pinact run` locally (see [pinact](https://github.com/suzuki-shunsuke/pinact))
  and commit the result.

## When they run, and which code they run

Every workflow has the same three triggers. In each case the workflow file and the repository files it checks out come
from the same commit, so the trigger decides which branch the code comes from. Each workflow file repeats this
explanation in a comment above its `on:` block.

| Trigger | When | Which code runs |
| ------- | ---- | --------------- |
| `pull_request` | **Before merge.** For every pull request (any target branch) when it is opened or reopened, and on every new push to the PR branch. | The workflow file and the checked-out code come from the PR's merge ref (`refs/pull/<number>/merge`: the PR branch merged into its target branch). A change to a workflow, or to the code it checks, takes effect in the PR that makes it, before anything is merged. |
| `push` to `main` | **After merge.** A merged PR is a push to `main`. | The workflow file and the code come from the new `main` commit. This confirms that `main` itself is healthy. Pushes to other branches do not trigger it (`branches: [main]`), so a PR is not checked twice. |
| `workflow_dispatch` | **Manual**, from the Actions tab, `gh workflow run` or the API. | The workflow file and the code come from the branch or tag chosen when starting it, by default the default branch. |

Further points:

- A pull request with merge conflicts has no merge ref, so nothing runs for it.
- Pull requests from forks run with a read-only token and no secrets.
- `pull_request_target` is deliberately not used. It runs the workflow from `main` with a privileged token against a
  pull request's untrusted code, which is a known way to leak secrets.
- Third-party actions are pinned to commit SHAs, so they run exactly that version whichever branch triggered the run.
- A concurrency group per workflow and pull request cancels superseded runs of a pull request. Runs on `main` are never
  cancelled.

## Security model

What protects the repository against a malicious pull request, including one from a fork:

- **No privileged events.** Only `pull_request`, `push` to `main` and `workflow_dispatch` are used: no
  `pull_request_target`, no `workflow_run` chains and no self-hosted runners. The jobs run on GitHub-hosted
  `ubuntu-24.04` runners, which are discarded after each job.
- **No secrets.** No workflow reads `secrets.*`.
- **Least privilege.** `permissions: {}` at the top of each file and `contents: read` per job. Checkout uses
  `persist-credentials: false`, so the token is not left in the git configuration.
- **No expression injection.** No `${{ }}` expression is used inside a `run:` step, so a PR title or branch name cannot
  inject shell code. The only expressions are in the concurrency group (a PR number) and the `github_token` input of
  the pinact action.
- **Pinned supply chain.** Every third-party action is pinned to a full commit SHA, and the tools they install are
  pinned too (`uv`, `actionlint`; `prek` through the version known to the pinned action; `jactionlint` through the
  version of the pinned action). `pytest.yml` installs from `uv.lock`, and the pre-commit hooks in
  `.pre-commit-config.yaml` are pinned to commit SHAs (`pre-commit autoupdate --freeze`).
- **No token for pull-request code.** `prek.yml` runs hooks defined by the pull request, so it passes no token to that
  step.
- **Bounded runs.** Every job has a timeout (10 or 15 minutes).
- **Reviewed changes.** [`CODEOWNERS`](../CODEOWNERS) makes the repository owner the owner of everything, including the
  workflows.

What a fork pull request can still do: run arbitrary code on a disposable runner for at most 15 minutes, which is
compute abuse. It cannot read secrets (there are none), write to the repository, touch `main` or publish anything.

The workflows are checked with `actionlint`, `jactionlint` (default profile) and `zizmor` (pedantic, offline), all of
which report no findings.

## Repository settings to enable

These settings live on GitHub, not in the files, so they cannot be enforced from the repository. The script
[`.github/scripts/reposettings.sh`](../scripts/reposettings.sh) applies all of them with the
[GitHub CLI](https://cli.github.com) (`gh`), using `gh repo edit` where it has a flag and `gh api` otherwise. Every
setting is explained in a comment next to the code that applies it.

```bash
.github/scripts/reposettings.sh --dry-run     # show the plan and the commands, change nothing
.github/scripts/reposettings.sh               # show the plan, ask for confirmation, apply
.github/scripts/reposettings.sh --yes --solo  # no questions; single-maintainer preset (see the note below)
.github/scripts/reposettings.sh --skip branch-protection,code-security
```

You need `gh` logged in (`gh auth login`) with ADMIN permission on the repository. The script continues past a setting
that fails (some need a paid plan) and exits with code 1 at the end; the settings are independent. The sections are
`fork-approval`, `workflow-permissions`, `sha-pinning`, `branch-protection` and `code-security`. It uses classic branch
protection, which on a private repository needs a paid GitHub plan; secret scanning on a private repository needs
GitHub Secret Protection.

The settings, as a checklist (check them under **Settings** if you prefer to set them by hand):

- [ ] **Actions > General > Fork pull request workflows:** require approval for all outside collaborators, so a first-time
      fork PR does not run automatically.
- [ ] **Actions > General > Workflow permissions:** read repository contents only, and clear "Allow GitHub Actions to
      create and approve pull requests".
- [ ] **Actions > General > Actions permissions:** require actions to be pinned to a full-length commit SHA.
- [ ] **Branches (or Rulesets) > `main`:**
  - [ ] require a pull request before merging, with a review
  - [ ] require review from Code Owners (see the note below)
  - [ ] require these status checks to pass: `prek (pre-commit hooks)`, `pytest (Python 3.14)`,
        `actionlint (workflow linter)`, `jactionlint (workflow security and policy linter)` and
        `pinact (actions pinned to SHAs)`
  - [ ] do not allow bypassing the rules, or at least know who can
- [ ] **Code security:** enable secret scanning with push protection, and Dependabot alerts.

Note on code owners: `CODEOWNERS` currently lists a single owner. If that owner is also the author of a pull request,
they cannot approve their own change, so requiring code owner review then needs a second owner, a team, or an
administrator bypass. For a single maintainer, run the script with `--solo`: it still requires a pull request, the
status checks and no bypass, but asks for no approving review and no code owner review.

## Known gaps and optional hardening

- **`zizmor`'s online audits do not run in CI.** They check for impostor commits and known vulnerable actions. Run them
  locally with a GitHub token, or in a workflow that pull-request code cannot trigger.
- **Network egress is not restricted.** [`step-security/harden-runner`](https://github.com/step-security/harden-runner)
  can block unexpected outbound connections, at the cost of one more third-party action.

## Maintaining the workflows

- **Dependency updates arrive as one pull request.** [`dependabot.yml`](../dependabot.yml) defines one
  multi-ecosystem group (`all-dependencies`) that the `uv`, `pre-commit` and `github-actions` entries join, so every
  Monday there is a single pull request with all updates, major ones included. A 14-day cooldown applies before Dependabot
  proposes a new release. The price of the bundle is that one failing or breaking update holds up the rest: take it out
  of the pull request or ignore it. The `pip` entry is commented out: with `uv.lock` committed, `uv` covers the Python
  dependencies, and enabling both would update the same dependency twice.
- **Adding or changing an action:** pin it with [pinact](https://github.com/suzuki-shunsuke/pinact) (`pinact run`), so
  `pinact.yml` stays green. Dependabot's `github-actions` entry keeps the pinned SHAs and their version comments
  current.
- **Keeping the same shape:** a new workflow should start with `permissions: {}`, give each job `contents: read` (or
  less), set `timeout-minutes`, use a concurrency group, check out with `persist-credentials: false`, and repeat the
  trigger explanation above its `on:` block.
- **Checking changes locally:** `pre-commit run --all-files` runs `actionlint`, `jactionlint`, `zizmor`, the schema
  checks for workflows and `dependabot.yml`, and the other hooks.
- **Reviewing a workflow change:** a pull request runs its own version of the workflows, so read changes under
  `.github/` and to `.pre-commit-config.yaml` as carefully as code. `CODEOWNERS` exists for this.
