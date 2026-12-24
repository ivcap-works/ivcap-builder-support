# ivcap-builder-support

Reusable GitHub Actions workflows ("builders") for the `ivcap-works` org, run on the org's self-hosted runners.
Repo: https://github.com/ivcap-works/ivcap-builder-support

This repo must stay **public** (public repos can only call public workflows) and must contain **no secrets**. The runner groups only accept jobs from the exact workflow files below, on `main`, so protect `main` (required reviews, restricted pushes).

## Builders

| Workflow | What it does | Runner label | Who may use it |
|---|---|---|---|
| `.github/workflows/poetry-build.yml` | runs `scripts/build-poetry.sh`: pinned Poetry + `poetry-plugin-ivcap` in a throw-away virtualenv, then `poetry ivcap docker-build`, and (default) a second step `scripts/docker-publish.sh` that logs in to the registry and pushes the image (`publish: false` = build only), in a chosen directory (**needs Docker on the runner**) | `piplup-ev` | any repo in the org |
| `.github/workflows/docker-publish.yml` | docker login, build, push | `docker-builder` | named repos only |
| `.github/workflows/make-deploy.yml` | docker login, `make -C <working-directory> <target>`, then logout and removal of the credentials (also when make fails) | `docker-builder` | named repos only |

`make-deploy.yml` inputs: `target` (required; letters, digits, `_ . -`, not starting with `-`) and `working-directory` (default `.`, must stay inside the repo) and `make-vars` (optional, one `KEY=VALUE` per line, passed as `make KEY=VALUE ... <target>`; blank lines and `#` comments are ignored; max 50 lines; keys are letters, digits and `_`). Each line is handed to make as a single argument, never through a shell, so quotes in a value are literal. Make expands a `$` in a value as usual, so write `$$` for a literal dollar. Make exports command-line variables to the recipes' environment. During make, `DOCKER_CONFIG` (a private config directory holding the login) and `REGISTRY` are set, so a plain `docker push $REGISTRY/...` in the Makefile works. **The Makefile runs with the robot login available, so it can use that account: only list repos you trust.**

Calling them: see `examples/`. Inputs are validated by the workflows. `docker-publish.yml` takes no secrets: the registry host and the single robot account are read from files on the Docker runner (next section).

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
      # publish: false                 # default true; false = build only, no login or push
      # image-name: my-svc             # default: built image name; _amd64 is appended
      # image-tag: ""                 # default: tag of the built image (git commit hash)
      # docker-domain: science-digital # default
      # project-id: my-project         # optional; extra namespace under docker-domain
```

`publish` defaults to **true**. The workflow then runs two steps: `scripts/build-poetry.sh` (`poetry ivcap docker-build`) and `scripts/docker-publish.sh`, which logs in with the robot account (files on the runner, next section), tags the image as `<registry>/<docker-domain>[/<project-id>]/<image-name>_<arch>:<image-tag>` and runs `docker push`. Set `publish: false` for a build-only run.

`arch` (default `amd64`) is passed to the plugin as `--arch`, so the build uses `--platform linux/amd64` whatever the runner host reports; it needs `poetry-plugin-ivcap` >= 0.6.4 (the script installs `>=0.6.4` by default and rejects an older `ivcap-plugin-version`). `image-tag`, if set, is passed to the build as `--tag` as well as used for the push.

Publish inputs: `docker-domain` (default `science-digital`), `project-id` (optional single path segment), `image-name` (default: the built image's name without tag and `_<arch>` suffix, e.g. `my_svc`) and `image-tag` (default: the built image's tag, the git commit hash). The login uses its own throw-away Docker config directory, so the robot login never touches the runner account's normal `~/.docker/config.json`. The image must be `amd64`. Without `project-id`, the registry layout remains `<registry>/<domain>/<name>_<arch>:<tag>`, e.g. `.../batch_tester_amd64:566c371`; with it, the layout is `<registry>/<domain>/<project-id>/<name>_<arch>:<tag>`. Check the layout against your registry.

The separate `docker-publish.yml` workflow builds and pushes directly in its **Build and push** step; the `project-id` option described here applies only to the Poetry workflow. The Poetry publish script rejects `project-id` values containing `/`.

## Registry credential on the Docker runner

All pushes to the local registry use one robot account, independent of image and repo. It is stored on the Docker runner machine, not in GitHub. Set it up once on that machine:

```
sudo install -d -m 0750 -o root -g github-runner /etc/ivcap-builder
printf '%s' 'registry.example.org:5000' | sudo tee /etc/ivcap-builder/registry-host >/dev/null
printf '%s' 'robot$name'                | sudo tee /etc/ivcap-builder/registry-user >/dev/null
sudo sh -c 'umask 077; cat > /etc/ivcap-builder/registry-token'      # type the password, then Ctrl-D
sudo chown root:github-runner /etc/ivcap-builder/registry-* && sudo chmod 0440 /etc/ivcap-builder/registry-*
```

- The workflow reads exactly these three files. The paths and the registry host are **not** inputs: a caller that could choose either could send the password to another host or read other files.
- Any code running in a job on that runner (Dockerfile, build scripts, plugins) runs as `github-runner` and can read the files. Keep the runner restricted to the `trusted` group and keep the robot account's rights to push only.
- To rotate the password, replace `registry-token` on the machine. Nothing changes in GitHub.
- A missing or unreadable file fails the job at the first step with a clear message.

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
