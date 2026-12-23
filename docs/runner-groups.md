# Self-hosted runner access: poetry builder for everyone, other builders for named repos

This describes what `setup-runner-groups.sh` does, so the same result can be set up by hand in the GitHub UI.

Status: written from GitHub's documentation, not yet run against the org. Test as described at the end.

## Goal

- Every repo in the org may use the **poetry builder** (a reusable workflow) on the local runner.
- Only a **named list of repos** may use the other builders (for example `docker-publish.yml`).
- The reusable workflows live in this repo (`ivcap-builder-support`), and the runners only accept jobs from those exact workflow files on `main`.

## Files (in this repo)

| File | Purpose |
|---|---|
| `.github/workflows/poetry-build.yml` | Reusable workflow: `poetry ivcap docker-build`, then `docker-publish.sh` (default). Needs Docker. Currently runs on label `piplup-ev`. |
| `.github/workflows/docker-publish.yml` | Reusable workflow: docker login + build + push. Runs on label `docker-builder`. |
| `.github/workflows/make-deploy.yml` | Reusable workflow: docker login, `make -C <dir> <target>`, logout and cleanup. Runs on label `docker-builder`. |
| `scripts/docker-publish.sh` | Logs in to the registry with the robot account (files on the runner), tags and pushes the image built by `build-poetry.sh`. |
| `scripts/build-poetry.sh` | Build script used by `poetry-build.yml`; fetched from `main` on every run. Needs python3 with venv and Docker on the runner. |
| `examples/poetry-caller.yml`, `examples/docker-caller.yml` | What a calling repo contains. |
| `scripts/setup-runner-groups.sh` | Creates/updates the two runner groups through the REST API. |

Background: the runner runs as the `github-runner` user from `/opt/actions-runner` on `piplup-ev`, which is also the only Kubernetes control-plane node. Moving the runner to a worker node is still open. Docker is not installed on `piplup-ev` and should not be.

This repo (`ivcap-builder-support`) must be public if any caller is public (a public repo can only call public workflows).

## The two runner groups

| | `poetry-only` | `trusted` |
|---|---|---|
| Repository access | All repositories | Selected repositories (the named list) |
| Allow public repositories | On | On |
| Workflow restriction | Selected workflows: `ivcap-works/ivcap-builder-support/.github/workflows/poetry-build.yml@refs/heads/main` | Selected workflows: one entry per builder, for example `.../poetry-build.yml@refs/heads/main`, `.../docker-publish.yml@refs/heads/main` and `.../make-deploy.yml@refs/heads/main` |
| Runner in the group | `piplup-ev` (label `piplup-ev`) | a runner on a worker node with Docker, label `docker-builder` |

A runner is in one group at a time, so each group needs its own runner. Do not put the Docker runner on the Kubernetes control-plane node.

"Allow public repositories" is off by default and GitHub warns that forks of public repos can run dangerous code on self-hosted runners. The workflow restriction (exact file, pinned to `main`, which only people who can merge to `main` can change) is what makes this acceptable here. The script turns it on for both groups; switch it off for `trusted` if the named repos are all private.

## What the script does (API calls)

Requires `gh` logged in as an org owner with the `admin:org` scope (`gh auth refresh -h github.com -s admin:org`). Reference: https://docs.github.com/en/rest/actions/self-hosted-runner-groups

1. Checks that `ivcap-builder-support` exists (`GET /repos/{org}/{CI_REPO}`).
2. Looks up each group by name (`GET /orgs/{org}/actions/runner-groups`).
3. `poetry-only`: creates it (`POST /orgs/{org}/actions/runner-groups`) or updates it (`PATCH .../{id}`) with
   `visibility=all`, `allows_public_repositories=true`, `restricted_to_workflows=true`,
   `selected_workflows=["ivcap-works/ivcap-builder-support/.github/workflows/poetry-build.yml@refs/heads/main"]`.
4. `trusted`: creates/updates it the same way with `visibility=selected` and one `selected_workflows` entry per builder in `TRUSTED_WORKFLOWS`. If `TRUSTED_WORKFLOWS` is empty, `restricted_to_workflows=false` (any workflow of the allowed repos).
5. Looks up the numeric id of every repo in `TRUSTED_REPOS` (`GET /repos/{org}/{repo}`) and sets them as the group's repository access (`PUT .../{id}/repositories`, which replaces the list).

It is a dry run unless `APPLY=1`. `ONLY=poetry|trusted|both` (default both) selects which group to set up. From the repo root: `make setup-poetry-runner`, `TRUSTED_REPOS="..." make setup-trusted-runner`, or `make setup-runner-groups` for both; add `APPLY=1` to apply. Direct example:

```
CI_REPO=ivcap-builder-support TRUSTED_REPOS="service-a service-b" bash scripts/setup-runner-groups.sh # preview
CI_REPO=ivcap-builder-support TRUSTED_REPOS="service-a service-b" APPLY=1 bash scripts/setup-runner-groups.sh  # apply
```

The script does **not** move runners between groups. I did not verify a runner-assignment endpoint, so do that step in the UI (below).

## The same thing in the UI

1. Org page > **Settings** > **Actions** > **Runner groups** > **New runner group**.
2. **`poetry-only`**
   - Name: `poetry-only`.
   - Repository access: *All repositories*.
   - Turn on *Allow public repositories*.
   - Under workflow access choose *Selected workflows* and add
     `ivcap-works/ivcap-builder-support/.github/workflows/poetry-build.yml@refs/heads/main`
     (full path with owner and repo; pin non-reusable workflows to a branch, written as `refs/heads/main`).
   - Create group.
3. **`trusted`**
   - Name: `trusted`.
   - Repository access: *Selected repositories*, then tick the named repos.
   - Turn on *Allow public repositories* if any of them are public.
   - Workflow access: *Selected workflows*, one entry per builder, same path format as above.
   - Create group.
4. **Runners**
   - Org **Settings** > **Actions** > **Runners** > click `piplup-ev` > *Runner group* dropdown > `poetry-only`.
   - For the Docker runner, register it on the worker node with `./config.sh --url https://github.com/<org> --token <token> --runnergroup trusted --labels docker-builder` (the registration token is short-lived; get a fresh one from the *New runner* page), then `sudo ./svc.sh install github-runner` and `sudo ./svc.sh start`.
5. In each calling repo: Settings > Actions > General must allow actions and reusable workflows.
6. In `ivcap-builder-support`: protect `main` (require pull request reviews, restrict who can push). The pinned paths trust that branch.

## Expected behaviour and how to test it

| Caller | Calls | Expected |
|---|---|---|
| any repo | `poetry-build.yml` | runs on `piplup-ev` |
| named repo | `docker-publish.yml` | runs on `docker-builder` |
| any other repo | `docker-publish.yml` | stays queued ("Waiting for a runner"); never runs |
| anyone | a modified copy of a builder, or a different branch | not accepted by the runner groups |

Test all four rows once. I have not seen how GitHub applies the workflow restriction to jobs inside called workflows, so this test is the real confirmation. Also check in the first run's log that `actions/checkout` fetched the calling repo (documented behaviour for called workflows, from an older docs page).

## Not covered

- The registry robot credential is read from files on the Docker runner (see README.md), not from GitHub secrets. Any job on that runner can read it, so keep that runner restricted to the `trusted` group.
- Docker access for the runner user is effectively root on that machine.
- Parallel jobs need more runner instances; with one runner per group, jobs run one after another.
