#!/usr/bin/env bash
# Publish a locally built Docker image to the internal (Harbor) registry.
#
# Modelled on the `docker-internal-login` / `docker-publish-internal` Make targets:
#  - uses its OWN, throw-away docker config directory, so the robot-account login
#    never touches the normal ~/.docker/config.json of the runner account;
#  - reuses the CLI plugins (buildx) of the normal docker config if present;
#  - logs in with the robot account (password via stdin, never on a command line),
#    tags the image as <registry>/<domain>[/<project-id>]/<name>:<tag> and pushes it;
#  - logs out and deletes the config directory on exit, also after a failure.
#
# The registry host, robot account name and password are read from root-owned
# files on the runner machine (see README.md, "Registry credential on the Docker
# runner"):
#   $CRED_DIR/registry-host   e.g. docker-registry.it.csiro.au
#   $CRED_DIR/registry-user   e.g. robot$science-digital+ivcap-robot
#   $CRED_DIR/registry-token  the robot account password
#
# Environment:
#   IMAGE_LOCAL    (required) local image to publish, e.g. my_svc_amd64:1a2b3c4
#                  (the `image` output of scripts/build-poetry.sh)
#   DOCKER_DOMAIN  [science-digital] project/domain in the registry
#   PROJECT_ID     [empty] optional additional namespace under the domain
#   IMAGE_NAME     [IMAGE_LOCAL without tag and _<arch> suffix] base name; the
#                  architecture is always appended: <IMAGE_NAME>_<arch>
#   IMAGE_TAG      [the tag of IMAGE_LOCAL, e.g. the git commit hash]
#
# Result: <registry>/<domain>[/<project-id>]/<name>_<arch>:<tag>
#   REQUIRE_ARCH   [amd64] the image must have this architecture
#   CRED_DIR       [/etc/ivcap-builder]
set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }

IMAGE_LOCAL="${IMAGE_LOCAL:-}"
DOCKER_DOMAIN="${DOCKER_DOMAIN:-science-digital}"
PROJECT_ID="${PROJECT_ID:-}"
IMAGE_NAME="${IMAGE_NAME:-}"
IMAGE_TAG="${IMAGE_TAG:-${IMAGE_LOCAL##*:}}"
REQUIRE_ARCH="${REQUIRE_ARCH:-amd64}"
CRED_DIR="${CRED_DIR:-/etc/ivcap-builder}"

# All of these may come from the calling repo: validate before use.
[[ -n "${IMAGE_LOCAL}" ]] || die "IMAGE_LOCAL is not set (no image was built or its name could not be read)."
[[ "${IMAGE_LOCAL}" =~ ^[a-z0-9][a-z0-9_./-]*:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]] || die "bad IMAGE_LOCAL '${IMAGE_LOCAL}'"
[[ "${DOCKER_DOMAIN}" =~ ^[a-z0-9]+([._-][a-z0-9]+)*$ ]] || die "bad DOCKER_DOMAIN '${DOCKER_DOMAIN}'"
[[ -z "${PROJECT_ID}" || "${PROJECT_ID}" =~ ^[a-z0-9]+([._-][a-z0-9]+)*$ ]] || die "bad PROJECT_ID '${PROJECT_ID}'"
[[ "${IMAGE_TAG}" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]] || die "bad IMAGE_TAG '${IMAGE_TAG}'"
if [[ -z "${IMAGE_NAME}" ]]; then
  IMAGE_NAME="${IMAGE_LOCAL%%:*}"
  # the plugin names images <name>_<arch>:<tag>; drop the arch suffix
  IMAGE_NAME="$(sed -E 's/_(amd64|x86_64|arm64|aarch64)$//' <<<"${IMAGE_NAME}")"
fi
[[ "${IMAGE_NAME}" =~ ^[a-z0-9]+([._/-][a-z0-9]+)*$ ]] || die "bad IMAGE_NAME '${IMAGE_NAME}'"
[[ "${REQUIRE_ARCH}" =~ ^[a-z0-9]+$ ]] || die "bad REQUIRE_ARCH"

command -v docker >/dev/null || die "docker not found on this runner"
for f in registry-host registry-user registry-token; do
  [[ -r "${CRED_DIR}/${f}" ]] || die "missing or unreadable ${CRED_DIR}/${f} on this runner"
done
REGISTRY="$(tr -d '\r\n' < "${CRED_DIR}/registry-host")"
[[ "${REGISTRY}" =~ ^[a-z0-9.-]+(:[0-9]{1,5})?$ ]] || die "bad registry host in ${CRED_DIR}/registry-host"
REGISTRY_USER="$(tr -d '\r\n' < "${CRED_DIR}/registry-user")"
[[ -n "${REGISTRY_USER}" ]] || die "${CRED_DIR}/registry-user is empty"

# The image must exist locally and have the expected architecture.
ARCH="$(docker image inspect --format '{{.Architecture}}' "${IMAGE_LOCAL}" 2>/dev/null)" \
  || die "local image '${IMAGE_LOCAL}' not found"
[[ "${ARCH}" == "${REQUIRE_ARCH}" ]] || die "image '${IMAGE_LOCAL}' is ${ARCH}, expected ${REQUIRE_ARCH}"

# The real architecture (amd64) is used in the name, whatever the local name said (x86_64).
IMAGE_NAME="${IMAGE_NAME}_${ARCH}"

REMOTE="${REGISTRY}/${DOCKER_DOMAIN}/${PROJECT_ID:+${PROJECT_ID}/}${IMAGE_NAME}:${IMAGE_TAG}"

# Own docker config directory (see header).
NORMAL_CONFIG="${DOCKER_CONFIG:-${HOME}/.docker}"
export DOCKER_CONFIG
DOCKER_CONFIG="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/docker-config.XXXXXX")"
chmod 700 "${DOCKER_CONFIG}"
cleanup() {
  docker logout "${REGISTRY}" >/dev/null 2>&1 || true
  rm -rf "${DOCKER_CONFIG}"
}
trap cleanup EXIT
# a fresh config dir has no CLI plugins; reuse the ones of the normal config (buildx)
if [[ -d "${NORMAL_CONFIG}/cli-plugins" ]]; then
  ln -sfn "${NORMAL_CONFIG}/cli-plugins" "${DOCKER_CONFIG}/cli-plugins"
fi

echo "==> Logging in to ${REGISTRY} as ${REGISTRY_USER}"
docker login "${REGISTRY}" --username "${REGISTRY_USER}" --password-stdin < "${CRED_DIR}/registry-token"

echo "==> Publishing ${IMAGE_LOCAL} as ${REMOTE}"
docker tag "${IMAGE_LOCAL}" "${REMOTE}"
docker push "${REMOTE}"
echo "==> Published ${REMOTE}"
