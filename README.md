# ivcap-builder-support

Reusable GitHub Actions workflows ("builders") for the `ivcap-works` org, run on the org's self-hosted runners.
Repo: https://github.com/ivcap-works/ivcap-builder-support

This repo must stay **public** (public repos can only call public workflows) and must contain **no secrets**. The runner groups only accept jobs from the exact workflow files below, on `main`, so protect `main` (required reviews, restricted pushes).

## Builders

| Workflow | What it does | Runner label | Who may use it |
|---|---|---|---|
| `.github/workflows/poetry-build.yml` | runs `scripts/build-poetry.sh`: pinned Poetry + `poetry-plugin-ivcap` in a throw-away virtualenv, then `poetry ivcap docker-build`, in a chosen directory (**needs Docker on the runner**) | `piplup-ev` | any repo in the org |
| `.github/workflows/docker-publish.yml` | docker login, build, push | `docker-builder` | named repos only |

Calling them: see `examples/`. Inputs are validated by the workflows; secrets (`REGISTRY_USER`, `REGISTRY_TOKEN`) are passed explicitly by the caller.

Example (any repo, `.github/workflows/build.yml`). The `on:` block is required; without it GitHub treats the file as invalid:

```yaml
name: build

on:                      # required: says when the workflow runs
  push:
    branches: [main]

jobs:
  build:
    uses: ivcap-works/ivcap-builder-support/.github/workflows/poetry-build.yml@main
    with:
      working-directory: "."
      poetry-version: "2.5.3"          # optional; default 2.5.3
      ivcap-plugin-version: "0.6.3"    # optional; empty = latest
```

## Testing the build locally

The build logic is a plain script, so you can run it on your own machine against any checkout, with no GitHub involved:

```
make test-poetry-build REPO_DIR=~/src/IVCAP/some-repo WORKING_DIR=services/api POETRY_VERSION=2.5.3 IVCAP_PLUGIN_VERSION=0.6.3
```

- `REPO_DIR`: path to a checkout of the repo to build (required).
- `WORKING_DIR`: directory inside it that holds `pyproject.toml`; default `.` (the repo root). This is the same value as the `working-directory` input of the workflow.
- `POETRY_VERSION`: exact Poetry version to install; default `2.5.3`.
- `IVCAP_PLUGIN_VERSION`: exact `poetry-plugin-ivcap` version; empty installs the latest release.

Without make: `cd <repo> && POETRY_VERSION=2.5.3 bash <this repo>/scripts/build-poetry.sh <working-directory>`.

What happens: Poetry and `poetry-plugin-ivcap` are installed into a temporary virtualenv, `poetry ivcap docker-build` runs in the working directory (it calls `docker buildx build`, so Docker must be installed and usable), and the virtualenv is deleted. Needs `python3` with the `venv` module.

Project requirements (from the plugin's source, version 0.6.3): `pyproject.toml` needs a PEP 621 `[project]` table with `name` (and normally `version`), a `Dockerfile` in the working directory (or `docker.dockerfile` in the plugin settings), and a `[tool.poetry-plugin-ivcap]` section. The plugin takes the image tag from `docker.tag` or the short git commit hash. A project with only `[tool.poetry]` fails with a `NoneType ... replace` error. The plugin reports a failed `docker build` but can still exit 0, so the script also checks its success message.

This tests the build, not the GitHub side (runner group rules, checkouts, the `github-runner` account, network access from `piplup-ev`). To check the runner machine itself, run the same script there as that account:

```
sudo -u github-runner -H env POETRY_VERSION=2.5.3 bash /path/to/build-poetry.sh /path/to/project
```

## Administration

Run `make help` for the targets: `setup-poetry-runner` (group for the poetry builder, all repos), `setup-trusted-runner` (group for all builders, `TRUSTED_REPOS` only) and `setup-runner-groups` (both). They preview by default; add `APPLY=1` to apply, for example `TRUSTED_REPOS="repo-a repo-b" APPLY=1 make setup-trusted-runner`. How the runner groups restrict who can use which builder, how to set them up in the UI or with `scripts/setup-runner-groups.sh`, and how to test the result: [docs/runner-groups.md](docs/runner-groups.md).

Status: written from GitHub's documentation and not yet run in the org. Run the test table in the docs once before relying on it.
