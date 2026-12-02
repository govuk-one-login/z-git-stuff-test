#!/usr/bin/env bash
# vim:shiftwidth=2
#
# Applies the recommended GitHub repository settings described in .github/workflows/README.md ("Repository settings to
# enable"). These settings live on GitHub, not in the repository's files, so they have to be applied through GitHub's
# API. Each one is explained below, next to the code that applies it.
#
# Uses the GitHub CLI (gh). Where `gh repo edit` has a flag for a setting it is used directly; otherwise the script
# falls back to `gh api`, which calls the REST API (gh has no command for Actions permissions or branch protection).
#
# Prerequisites: gh installed and logged in (`gh auth login`) with ADMIN permission on the repository.
#
# Usage:
#   .github/scripts/reposettings.sh --dry-run          show what would be changed, change nothing
#   .github/scripts/reposettings.sh                    show the plan, ask for confirmation, apply
#   .github/scripts/reposettings.sh --yes --solo       no questions, single-maintainer preset (see --solo)
#   .github/scripts/reposettings.sh -R owner/repo --skip branch-protection,code-security
#
# Exit code: 0 everything applied (or dry run), 1 at least one setting could not be applied, 2 bad usage,
# 3 prerequisites missing (gh not installed or not logged in, no admin permission).

set -o errexit
set -o pipefail
set -o nounset

# The gh command; override for testing, e.g. GH="/path/to/stub".
read -r -a gh <<< "${GH:-gh}"

SECTIONS="fork-approval,workflow-permissions,sha-pinning,branch-protection,code-security"

usage() {
  cat << 'X'
Usage: reposettings.sh [options]

Applies the recommended GitHub repository settings (see .github/workflows/README.md).

Options:
  -R, --repo OWNER/REPO  repository to change (default: the repository of the current directory)
  -b, --branch NAME      branch to protect (default: the repository's default branch)
  -n, --dry-run          print what would be done, change nothing
  -y, --yes              do not ask for confirmation
      --solo             single-maintainer preset: do not require an approving review or code owner review
                         (a code owner cannot approve their own pull request, so with a single owner these two
                         requirements would block every merge)
      --skip LIST        comma separated settings to leave alone: fork-approval, workflow-permissions, sha-pinning,
                         branch-protection, code-security
  -h, --help             show this help

Environment:
  REQUIRED_CHECKS    status checks required before merging, separated by "|"
                     (default: the five checks of .github/workflows)
  FORK_APPROVAL      fork pull request approval policy (default: all_external_contributors)
  UP_TO_DATE         require branches to be up to date before merging, true or false (default: true)
  GH                 the gh command (default: gh)

Exit code: 0 done (or dry run), 1 a setting failed, 2 bad usage, 3 prerequisites missing.
X
}

die() {
  echo "$(basename "$0"): $1" >&2
  exit "${2:-3}"
}

repo=""
branch=""
dry_run=0
assume_yes=0
solo=0
skip=","

while [[ $# -gt 0 ]]; do
  case "$1" in
    -R | --repo) repo="${2:-}"; shift 2 || die "missing value for $1" 2 ;;
    -b | --branch) branch="${2:-}"; shift 2 || die "missing value for $1" 2 ;;
    -n | --dry-run) dry_run=1; shift ;;
    -y | --yes) assume_yes=1; shift ;;
    --solo) solo=1; shift ;;
    --skip) skip=",${2:-},"; shift 2 || die "missing value for $1" 2 ;;
    -h | --help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# Reject unknown section names early, so a typo does not silently skip nothing.
for name in $(echo "$skip" | tr ',' ' '); do
  [[ ",$SECTIONS," == *",$name,"* ]] || die "unknown setting to skip: $name (choose from $SECTIONS)" 2
done

skipped() {
  [[ "$skip" == *",$1,"* ]]
}

# --------------------------------------------------------------------------------------------- prerequisites
command -v "${gh[0]}" > /dev/null 2>&1 || die "the GitHub CLI (gh) is not installed: https://cli.github.com"
"${gh[@]}" auth status > /dev/null 2>&1 || die "gh is not logged in: run 'gh auth login'"

repo_args=()
[[ -n "$repo" ]] && repo_args=("$repo")

# Reads one field of the repository with gh's built-in jq, e.g. field nameWithOwner .nameWithOwner
field() {
  "${gh[@]}" repo view ${repo_args[@]+"${repo_args[@]}"} --json "$1" --jq "$2"
}

repo="$(field nameWithOwner .nameWithOwner)" || die "cannot read the repository (run inside a clone, or use --repo)"
permission="$(field viewerPermission .viewerPermission)"
private="$(field isPrivate .isPrivate)"
[[ -n "$branch" ]] || branch="$(field defaultBranchRef .defaultBranchRef.name)"

[[ "$permission" == "ADMIN" ]] || die "you need ADMIN permission on $repo to change these settings (you have: $permission)"

# --------------------------------------------------------------------------------------------- the settings
fork_approval="${FORK_APPROVAL:-all_external_contributors}"
up_to_date="${UP_TO_DATE:-true}"

# Status checks that must pass before a pull request can be merged. These are the job names of the workflows in
# .github/workflows (GitHub identifies a check by its job name).
checks=(
  "prek (pre-commit hooks)"
  "pytest (Python 3.14)"
  "actionlint (workflow linter)"
  "jactionlint (workflow security and policy linter)"
  "pinact (actions pinned to SHAs)"
)
[[ -z "${REQUIRED_CHECKS:-}" ]] || IFS='|' read -r -a checks <<< "$REQUIRED_CHECKS"

approvals=1
code_owner_review=true
if [[ $solo -eq 1 ]]; then
  approvals=0
  code_owner_review=false
fi

echo "Repository:  $repo ($([[ "$private" == "true" ]] && echo private || echo public))"
echo "Branch:      $branch"
echo "Mode:        $([[ $dry_run -eq 1 ]] && echo "dry run, nothing will be changed" || echo "apply")$([[ $solo -eq 1 ]] && echo ", solo preset")"
echo
echo "Settings:"
skipped fork-approval || echo "  fork-approval         fork pull request workflows need approval: $fork_approval"
skipped workflow-permissions || echo "  workflow-permissions  default GITHUB_TOKEN is read-only; Actions cannot approve pull requests"
skipped sha-pinning || echo "  sha-pinning           actions must be pinned to a full commit SHA"
skipped branch-protection || echo "  branch-protection     $branch: pull request, $approvals approval(s), code owner review $code_owner_review, ${#checks[@]} required checks, admins included"
skipped code-security || echo "  code-security         Dependabot alerts, secret scanning, secret scanning push protection"
echo

if [[ $dry_run -eq 0 && $assume_yes -eq 0 ]]; then
  [[ -t 0 ]] || die "not a terminal: pass --yes to apply without asking" 2
  read -r -p "Apply these settings to $repo? [y/N] " answer
  [[ "$answer" == "y" || "$answer" == "Y" ]] || { echo "Nothing changed."; exit 0; }
fi

failures=0

# Runs one command that changes a setting (or just prints it in a dry run). A failure is reported and counted, but
# does not stop the remaining settings: they are independent, and some need a paid plan or an organisation policy.
apply() {
  local description="$1"
  shift
  printf '  %s ' "$([[ $dry_run -eq 1 ]] && echo "would run:" || echo "running:")"
  printf '%q ' "$@"
  echo
  [[ $dry_run -eq 0 ]] || return 0
  local output
  if output="$("$@" 2>&1)"; then
    echo "    ok: $description"
  else
    echo "    FAILED: $description"
    printf '%s\n' "$output" | sed 's/^/      /'
    failures=$((failures + 1))
  fi
}

# ---- 1. fork-approval -------------------------------------------------------------------------------------------
# Setting:  Settings > Actions > General > "Fork pull request workflows from outside collaborators".
# Value:    all_external_contributors = a maintainer must approve the workflow runs of EVERY pull request from an
#           outside collaborator (the other values only ask for first-time contributors).
# Why:      The pull_request workflows run the code of the pull request (tests, hooks). Approval lets you look at a
#           stranger's pull request before any of that code runs on a runner.
# API:      PUT /repos/{owner}/{repo}/actions/permissions/fork-pr-contributor-approval
if ! skipped fork-approval; then
  echo "[fork-approval]"
  apply "fork pull request workflows need approval ($fork_approval)" \
    "${gh[@]}" api --method PUT "repos/$repo/actions/permissions/fork-pr-contributor-approval" \
    -f approval_policy="$fork_approval"
fi

# ---- 2. workflow-permissions ------------------------------------------------------------------------------------
# Setting:  Settings > Actions > General > "Workflow permissions".
# Value:    default_workflow_permissions=read ("Read repository contents and packages permissions") and
#           can_approve_pull_request_reviews=false (clears "Allow GitHub Actions to create and approve pull requests").
# Why:      A workflow that forgets to declare `permissions:` then gets a read-only token, and a compromised workflow
#           cannot approve pull requests, which would defeat required reviews. (The workflows here also declare
#           `permissions: {}` themselves; this is the safety net for future ones.)
# API:      PUT /repos/{owner}/{repo}/actions/permissions/workflow
if ! skipped workflow-permissions; then
  echo "[workflow-permissions]"
  apply "default token read-only, Actions cannot approve pull requests" \
    "${gh[@]}" api --method PUT "repos/$repo/actions/permissions/workflow" \
    -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false
fi

# ---- 3. sha-pinning ---------------------------------------------------------------------------------------------
# Setting:  Settings > Actions > General > "Actions permissions" > "Require actions to be pinned to a full-length
#           commit SHA".
# Value:    sha_pinning_required=true. A workflow that uses an action by tag or branch (for example
#           actions/checkout@v4) then fails to start; only full commit SHAs are accepted.
# Why:      Tags and branches can be moved to malicious code. A commit SHA cannot. The pinact workflow checks the same
#           thing in a pull request; this setting makes GitHub enforce it for every run.
# API:      PUT /repos/{owner}/{repo}/actions/permissions. The same call also carries `enabled` and `allowed_actions`,
#           so the current allowed_actions value is read first and sent back unchanged: only the pinning flag changes.
if ! skipped sha-pinning; then
  echo "[sha-pinning]"
  allowed="$("${gh[@]}" api "repos/$repo/actions/permissions" --jq .allowed_actions 2> /dev/null || true)"
  allowed_args=()
  [[ -z "$allowed" ]] || allowed_args=(-f allowed_actions="$allowed")
  apply "actions must be pinned to a full commit SHA" \
    "${gh[@]}" api --method PUT "repos/$repo/actions/permissions" \
    -F enabled=true -F sha_pinning_required=true ${allowed_args[@]+"${allowed_args[@]}"}
fi

# ---- 4. branch-protection ---------------------------------------------------------------------------------------
# Setting:  Settings > Branches > branch protection rule for the default branch (classic branch protection; GitHub's
#           newer "rulesets" can express the same rules).
# Values:   - a pull request is required before merging, with required_approving_review_count approvals
#             (1; 0 with --solo)
#           - require_code_owner_reviews: the code owners in .github/CODEOWNERS must approve (true; false with --solo).
#             With a single owner who is also the author, nobody else can approve, hence --solo.
#           - dismiss_stale_reviews: a new push removes earlier approvals, so approved code cannot change afterwards
#           - required status checks (the five workflow jobs) must pass, with strict=$UP_TO_DATE: the branch must be
#             up to date with the base branch before merging
#           - enforce_admins: the rules also apply to administrators, so nobody can bypass them unnoticed
#           - no force pushes and no deleting the branch
# Why:      The workflows run on pull requests, but nothing forces a merge to wait for them or for a review unless
#           the branch is protected. This is what turns the checks into a gate, and what makes CODEOWNERS effective.
# Note:     Branch protection on private repositories needs a paid GitHub plan; otherwise GitHub answers 403 and this
#           step is reported as failed.
# API:      PUT /repos/{owner}/{repo}/branches/{branch}/protection. All four top-level keys are required by the API;
#           `restrictions=null` means "anyone with write access may push" (to a protected branch that still means
#           through a pull request).
if ! skipped branch-protection; then
  echo "[branch-protection]"
  check_args=()
  for check in "${checks[@]}"; do
    check_args+=(-f "required_status_checks[contexts][]=$check")
  done
  apply "protect $branch" \
    "${gh[@]}" api --method PUT "repos/$repo/branches/$branch/protection" \
    -F "required_status_checks[strict]=$up_to_date" "${check_args[@]}" \
    -F enforce_admins=true \
    -F "required_pull_request_reviews[required_approving_review_count]=$approvals" \
    -F "required_pull_request_reviews[require_code_owner_reviews]=$code_owner_review" \
    -F "required_pull_request_reviews[dismiss_stale_reviews]=true" \
    -F restrictions=null \
    -F allow_force_pushes=false -F allow_deletions=false
fi

# ---- 5. code-security -------------------------------------------------------------------------------------------
if ! skipped code-security; then
  echo "[code-security]"

  # Setting:  Settings > Code security > "Dependabot alerts".
  # Why:      GitHub tells you when a dependency in uv.lock has a known vulnerability. (Dependabot's version updates,
  #           configured in .github/dependabot.yml, are separate and need no setting.)
  # API:      PUT /repos/{owner}/{repo}/vulnerability-alerts. gh has no command for it.
  apply "Dependabot alerts" \
    "${gh[@]}" api --method PUT "repos/$repo/vulnerability-alerts"

  # Setting:  Settings > Code security > "Secret scanning" and "Push protection".
  # Why:      Secret scanning finds committed credentials; push protection blocks a push that contains one before it
  #           lands in the history. Useful for a repository that deals with AWS profiles and accounts.
  # Note:     Free for public repositories. Private repositories need GitHub Secret Protection (paid); otherwise
  #           GitHub answers 422 and this step is reported as failed.
  # Direct:   newer gh versions have flags on `gh repo edit`; use them when this gh knows them.
  # Fallback: PATCH /repos/{owner}/{repo} with security_and_analysis, through `gh api`.
  if "${gh[@]}" repo edit --help 2> /dev/null | grep -q -e '--enable-secret-scanning-push-protection'; then
    apply "secret scanning and push protection (gh repo edit)" \
      "${gh[@]}" repo edit "$repo" --enable-secret-scanning --enable-secret-scanning-push-protection
  else
    apply "secret scanning and push protection (gh api)" \
      "${gh[@]}" api --method PATCH "repos/$repo" \
      -f "security_and_analysis[secret_scanning][status]=enabled" \
      -f "security_and_analysis[secret_scanning_push_protection][status]=enabled"
  fi
fi

# --------------------------------------------------------------------------------------------------------- result
echo
if [[ $dry_run -eq 1 ]]; then
  echo "Dry run: nothing was changed."
elif [[ $failures -gt 0 ]]; then
  echo "$failures setting(s) could not be applied, see above."
  exit 1
else
  echo "All settings applied. Review them under https://github.com/$repo/settings"
fi
