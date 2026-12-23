# ivcap-builder-support: administration and test targets
# Repo: https://github.com/ivcap-works/ivcap-builder-support

ORG           ?= ivcap-works
CI_REPO       ?= ivcap-builder-support
# Space-separated repo names allowed to use the "trusted" runner group
TRUSTED_REPOS ?= "ivcap-core"
# Preview by default; use APPLY=1 to make changes
APPLY         ?= 0

# test-poetry-build: REPO_DIR = a checkout of the repo to build,
# WORKING_DIR = directory inside it holding pyproject.toml ("." = repo root),
# POETRY_VERSION = exact Poetry version to install (default 2.5.3)
REPO_DIR       ?=
WORKING_DIR    ?= .
POETRY_VERSION ?= 2.5.3
# optional exact poetry-plugin-ivcap version (empty = latest)
IVCAP_PLUGIN_VERSION ?=

.PHONY: help setup-poetry-runner setup-trusted-runner setup-runner-groups test-poetry-build

help:
	@echo "Targets (setup-* preview by default; add APPLY=1 to apply):"
	@echo "  setup-poetry-runner    group for the poetry builder: all repos"
	@echo "  setup-trusted-runner   group for all builders: TRUSTED_REPOS only"
	@echo "  setup-runner-groups    both of the above"
	@echo "  test-poetry-build      run scripts/build-poetry.sh locally (needs Docker)"
	@echo "Examples:"
	@echo "  TRUSTED_REPOS=\"repo-a repo-b\" APPLY=1 make setup-trusted-runner"
	@echo "  make test-poetry-build REPO_DIR=~/src/IVCAP/some-repo WORKING_DIR=services/api POETRY_VERSION=2.5.3"
	@echo "Details: README.md, docs/runner-groups.md"

setup-poetry-runner:
	$(call run_setup,poetry)

setup-trusted-runner:
	@test -n "$(TRUSTED_REPOS)" || { echo "ERROR: set TRUSTED_REPOS=\"repo-a repo-b\"" >&2; exit 1; }
	$(call run_setup,trusted)

setup-runner-groups: setup-poetry-runner setup-trusted-runner

test-poetry-build:
	@test -n "$(REPO_DIR)" || { echo "ERROR: set REPO_DIR=<path to a checkout of the repo to build>" >&2; exit 1; }
	@test -d "$(REPO_DIR)" || { echo "ERROR: REPO_DIR '$(REPO_DIR)' is not a directory" >&2; exit 1; }
	cd "$(REPO_DIR)" && POETRY_VERSION="$(POETRY_VERSION)" IVCAP_PLUGIN_VERSION="$(IVCAP_PLUGIN_VERSION)" bash "$(CURDIR)/scripts/build-poetry.sh" "$(WORKING_DIR)"

define run_setup
ORG="$(ORG)" CI_REPO="$(CI_REPO)" TRUSTED_REPOS="$(TRUSTED_REPOS)" APPLY="$(APPLY)" ONLY="$(1)" \
	bash scripts/setup-runner-groups.sh
endef
