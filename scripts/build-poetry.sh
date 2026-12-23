#!/usr/bin/env bash
# Build a service's Docker image with `poetry ivcap docker-build`, using a pinned
# Poetry plus poetry-plugin-ivcap in a throw-away virtualenv.
#
# REQUIRES DOCKER (with buildx) on the machine running it: the plugin runs
# `docker buildx build`. Docker access is effectively root on that machine.
#
# Usage: [POETRY_VERSION=<x.y.z>] [IVCAP_PLUGIN_VERSION=<x.y.z>] build-poetry.sh [working-directory]
# POETRY_VERSION defaults to 2.5.3.
#
# PUBLISH=1 runs `poetry ivcap docker-publish` (build + push with the ivcap CLI)
# instead of `docker-build`. That needs the `ivcap` CLI on the runner.
#
# poetry-plugin-ivcap is installed next to Poetry (same virtualenv, so Poetry
# loads it). IVCAP_PLUGIN_VERSION pins it; if empty, the latest release is used.
#
# Used by .github/workflows/poetry-build.yml, which fetches this script from
# this repo (ref: main) on every run. Nothing needs to be installed on the
# runner except python3 with the venv module.
set -euo pipefail

WD="${1:-.}"
POETRY_VERSION="${POETRY_VERSION:-2.5.3}"
IVCAP_PLUGIN_VERSION="${IVCAP_PLUGIN_VERSION:-}"
PUBLISH="${PUBLISH:-0}"

die() { echo "ERROR: $*" >&2; exit 1; }

[[ "${POETRY_VERSION}" =~ ^[0-9]+(\.[0-9]+){1,3}([A-Za-z0-9.+-]*)?$ ]] \
  || die "POETRY_VERSION must be an exact version such as 1.2.3 (got '${POETRY_VERSION}')."
if [[ -n "${IVCAP_PLUGIN_VERSION}" ]]; then
  [[ "${IVCAP_PLUGIN_VERSION}" =~ ^[0-9]+(\.[0-9]+){1,3}([A-Za-z0-9.+-]*)?$ ]] \
    || die "IVCAP_PLUGIN_VERSION must be an exact version such as 0.6.3 (got '${IVCAP_PLUGIN_VERSION}')."
  PLUGIN_SPEC="poetry-plugin-ivcap==${IVCAP_PLUGIN_VERSION}"
else
  PLUGIN_SPEC="poetry-plugin-ivcap"
  echo "NOTE: IVCAP_PLUGIN_VERSION not set; installing the latest poetry-plugin-ivcap."
fi
case "${WD}" in
  ""|/*|*..*|*[!A-Za-z0-9._/-]*) die "bad working directory '${WD}'" ;;
esac
[[ -d "${WD}" ]] || die "working directory '${WD}' does not exist"
[[ -f "${WD}/pyproject.toml" ]] || die "no pyproject.toml in '${WD}'"
command -v python3 >/dev/null || die "python3 not found on this runner"
[[ "${PUBLISH}" == "0" || "${PUBLISH}" == "1" ]] || die "PUBLISH must be 0 or 1"
if [[ "${PUBLISH}" == "1" ]]; then
  command -v ivcap >/dev/null || die "ivcap CLI not found on this runner (poetry ivcap docker-publish needs it)"
fi
command -v docker >/dev/null || die "docker not found on this runner (poetry ivcap docker-build needs it)"

VENV="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/poetry-venv.XXXXXX")"
trap 'rm -rf "${VENV}"' EXIT

echo "==> Installing poetry==${POETRY_VERSION} and ${PLUGIN_SPEC} into a temporary virtualenv"
python3 -m venv "${VENV}" || die "python3 -m venv failed (install python3-venv on the runner)"
"${VENV}/bin/python" -m pip install --disable-pip-version-check --quiet "poetry==${POETRY_VERSION}" "${PLUGIN_SPEC}"

echo "==> Plugins loaded by Poetry:"
"${VENV}/bin/poetry" self show plugins || die "could not list Poetry plugins"

if [[ "${PUBLISH}" == "1" ]]; then SUB="docker-publish"; else SUB="docker-build"; fi
echo "==> poetry ivcap ${SUB} in ${WD}"
cd "${WD}"
LOG="${VENV}/ivcap.log"
set +e
"${VENV}/bin/poetry" ivcap "${SUB}" 2>&1 | tee "${LOG}"
rc=${PIPESTATUS[0]}
set -e
# The plugin reports a failed docker build in its output but may still exit 0,
# so check its own success messages as well as the exit code.
[[ "${rc}" -eq 0 ]] || die "poetry ivcap ${SUB} failed (exit ${rc})"
grep -q "Docker build completed successfully" "${LOG}" \
  || die "docker build did not report success (see output above)"
if [[ "${PUBLISH}" == "1" ]]; then
  grep -q "package push completed successfully" "${LOG}" \
    || die "package push did not report success (see output above)"
  echo "==> Docker image built and published."
else
  echo "==> Docker image built."
fi
