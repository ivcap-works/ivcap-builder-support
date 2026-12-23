#!/usr/bin/env bash
# =============================================================================
# setup-runner-groups.sh
#
# Creates/updates two organization runner groups with the GitHub REST API:
#
#   poetry-only : ALL repos (public allowed), only the poetry builder workflow
#   trusted     : SELECTED repos only, only the listed builder workflows
#                 (or all workflows if TRUSTED_WORKFLOWS is empty)
#
# Uses the endpoints documented at
#   https://docs.github.com/en/rest/actions/self-hosted-runner-groups
#   POST  /orgs/{org}/actions/runner-groups
#   PATCH /orgs/{org}/actions/runner-groups/{id}
#   PUT   /orgs/{org}/actions/runner-groups/{id}/repositories
#
# Dry run by default (prints the calls, changes nothing). Apply with APPLY=1.
# Requires: gh (GitHub CLI), logged in as an org owner with the admin:org scope
#   gh auth refresh -h github.com -s admin:org
#
# Not done here: moving/registering runners into the groups (see README.md).
#
# Environment:
#   ORG                [ivcap-works]
#   CI_REPO            repo holding the reusable workflows   (required)
#   TRUSTED_REPOS      space-separated repo names allowed to use group `trusted`
#   POETRY_WORKFLOW    [poetry-build.yml]
#   TRUSTED_WORKFLOWS  [poetry-build.yml docker-publish.yml make-deploy.yml]  ("" = all workflows)
#   BUILDER_REF        [refs/heads/main]
#   POETRY_GROUP       [poetry-only]
#   TRUSTED_GROUP      [trusted]
#   ONLY               [both] poetry | trusted | both  (which group to set up)
#   APPLY              [0]
# =============================================================================
set -euo pipefail

ORG="${ORG:-ivcap-works}"
CI_REPO="${CI_REPO:-}"
TRUSTED_REPOS="${TRUSTED_REPOS:-}"
POETRY_WORKFLOW="${POETRY_WORKFLOW:-poetry-build.yml}"
TRUSTED_WORKFLOWS="${TRUSTED_WORKFLOWS-poetry-build.yml docker-publish.yml make-deploy.yml}"
BUILDER_REF="${BUILDER_REF:-refs/heads/main}"
POETRY_GROUP="${POETRY_GROUP:-poetry-only}"
TRUSTED_GROUP="${TRUSTED_GROUP:-trusted}"
APPLY="${APPLY:-0}"
ONLY="${ONLY:-both}"

die() { echo "ERROR: $*" >&2; exit 1; }
re_name='^[A-Za-z0-9._-]+$'

command -v gh >/dev/null || die "gh (GitHub CLI) not found."
[[ -n "${CI_REPO}" ]] || die "CI_REPO is required (the repo holding the reusable workflows)."
case "${ONLY}" in poetry|trusted|both) ;; *) die "ONLY must be poetry, trusted or both." ;; esac
if [[ "${ONLY}" != "poetry" ]]; then
  [[ -n "${TRUSTED_REPOS}" ]] || die "TRUSTED_REPOS is required for the trusted group (space-separated repo names)."
fi
for v in "${ORG}" "${CI_REPO}" "${POETRY_GROUP}" "${TRUSTED_GROUP}" "${POETRY_WORKFLOW}"; do
  [[ "${v}" =~ ${re_name} ]] || die "unexpected characters in '${v}'"
done
for v in ${TRUSTED_REPOS} ${TRUSTED_WORKFLOWS}; do
  [[ "${v}" =~ ${re_name} ]] || die "unexpected characters in '${v}'"
done
[[ "${BUILDER_REF}" =~ ^refs/(heads|tags)/[A-Za-z0-9._/-]+$|^[0-9a-f]{40}$ ]] \
  || die "BUILDER_REF must be refs/heads/<branch>, refs/tags/<tag> or a full 40-char SHA."

[[ "${APPLY}" == "1" ]] && echo "MODE: APPLY" || echo "MODE: DRY RUN (set APPLY=1 to apply)"

wf_path() { echo "${ORG}/${CI_REPO}/.github/workflows/$1@${BUILDER_REF}"; }

gh_read() { gh api "$@"; }                       # read-only calls always run
gh_write() {                                       # mutating calls: dry-run unless APPLY=1
  if [[ "${APPLY}" == "1" ]]; then gh api "$@"
  else printf '  [dry-run] gh api'; printf ' %q' "$@"; printf '\n'; fi
}

group_id() {   # prints the id of an org runner group by name, or nothing
  gh_read --paginate "/orgs/${ORG}/actions/runner-groups" \
    --jq ".runner_groups[] | select(.name==\"$1\") | .id"
}

repo_id() { gh_read "/repos/${ORG}/$1" --jq .id; }

# upsert_group NAME VISIBILITY WORKFLOWS...   (WORKFLOWS empty => unrestricted)
upsert_group() {
  local name="$1" vis="$2"; shift 2
  local -a wf=("$@") args=()
  args+=(-f "name=${name}" -f "visibility=${vis}" -F allows_public_repositories=true)
  if [[ ${#wf[@]} -gt 0 ]]; then
    args+=(-F restricted_to_workflows=true)
    local w; for w in "${wf[@]}"; do args+=(-f "selected_workflows[]=$(wf_path "${w}")"); done
  else
    args+=(-F restricted_to_workflows=false)
  fi

  local id; id="$(group_id "${name}")"
  if [[ -n "${id}" ]]; then
    echo "==> group '${name}' exists (id ${id}): updating"
    gh_write -X PATCH "/orgs/${ORG}/actions/runner-groups/${id}" "${args[@]}"
  else
    echo "==> group '${name}' not found: creating"
    gh_write -X POST "/orgs/${ORG}/actions/runner-groups" "${args[@]}"
  fi
}

echo "Checking that ${ORG}/${CI_REPO} exists..."
gh_read "/repos/${ORG}/${CI_REPO}" --jq '"  ok: " + .full_name + " (visibility: " + .visibility + ")"'

if [[ "${ONLY}" == "poetry" || "${ONLY}" == "both" ]]; then
# --- group 1: poetry-only: all repos, one workflow ---------------------------
  upsert_group "${POETRY_GROUP}" all "${POETRY_WORKFLOW}"
fi

if [[ "${ONLY}" == "trusted" || "${ONLY}" == "both" ]]; then
  # --- group 2: trusted: selected repos, listed workflows -----------------------
  declare -a TW=()
  # shellcheck disable=SC2206
  TW=(${TRUSTED_WORKFLOWS})
  upsert_group "${TRUSTED_GROUP}" selected "${TW[@]}"

  echo "==> setting repository access for '${TRUSTED_GROUP}'"
  ids=()
  for r in ${TRUSTED_REPOS}; do
    i="$(repo_id "${r}")" || die "cannot find ${ORG}/${r}"
    echo "  ${r} -> ${i}"
    ids+=(-F "selected_repository_ids[]=${i}")
  done
  tid="$(group_id "${TRUSTED_GROUP}")"
  if [[ -n "${tid}" ]]; then
    gh_write -X PUT "/orgs/${ORG}/actions/runner-groups/${tid}/repositories" "${ids[@]}"
  else
    echo "  (group '${TRUSTED_GROUP}' does not exist yet in a dry run; this PUT runs after creation)"
    echo "  [dry-run] gh api -X PUT /orgs/${ORG}/actions/runner-groups/<new id>/repositories ${ids[*]}"
  fi
fi

echo
echo "Done (${ONLY}). Next (manual): put the runners into the groups, see docs/runner-groups.md."
echo "Verify:  gh api /orgs/${ORG}/actions/runner-groups --jq '.runner_groups[] | {name,visibility,allows_public_repositories,restricted_to_workflows,selected_workflows}'"
