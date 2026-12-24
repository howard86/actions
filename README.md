# actions

Shared GitHub Actions for Bun + Turbo monorepos. This repo is the single source
of truth for third-party action versions — consumers reference the building
blocks here instead of pinning `actions/checkout`, `oven-sh/setup-bun`,
`crate-ci/typos`, and other tools in every repo.

It exposes two layers:

- **Composite actions** — `setup` and `quality` — step-level building blocks you
  drop into your own jobs.
- **A reusable workflow** — `.github/workflows/ci.yml` — the batteries-included
  full-CI job: setup and quality checks for GitHub-hosted runners, plus the `bun run`
  gates (`check`, `typecheck`, `knip`, `test`, `build`). Adopt it wholesale for
  a simple repo, or use the composites à la carte for a complex one — note the
  gates, `knip` included, exist only in the workflow, not in any composite.

## How consumers pin

Pin to a **commit SHA** with a trailing version comment, and let Dependabot /
Renovate (already configured in the consumer repos for the `github-actions`
ecosystem) bump it:

```yaml
uses: howard86/actions/setup@<sha> # v2.0.0
```

Releases here are cut by release-please as `vX.Y.Z` tags; your updater resolves
the SHA from those tags.

## Reusable workflow: `ci.yml`

```yaml
# .github/workflows/ci.yml in a consumer repo
name: CI
on:
  push:
    branches: [main]
  pull_request:
    branches: [main]

jobs:
  ci:
    uses: howard86/actions/.github/workflows/ci.yml@<sha> # v2.0.0
    permissions:
      contents: read
    with:
      node-version: "24"        # omit to skip Node setup
      run-test: true
      run-build: ${{ github.event_name == 'push' && github.ref == 'refs/heads/main' }}
    secrets:
      gitleaks-license: ${{ secrets.GITLEAKS_LICENSE }}   # optional
```

Runs, in order: checkout (fetch-depth 0) → Bun (+ optional Node) → Turbo & Bun
caches → `bun install --frozen-lockfile` → `bun run check` → typos → gitleaks →
actionlint → `bun run typecheck` → `bun run knip` → `bun run test` →
`bun run build`.

| Input | Type | Default | Notes |
|-------|------|---------|-------|
| `node-version` | string | `""` | Empty skips Node setup. |
| `run-test` | boolean | `true` | Set `false` if the repo has no tests. |
| `run-build` | boolean | `true` | Pass an expression to build on `main` only. |
| `working-directory` | string | `"."` | Install/run scripts in a subdirectory. typos/gitleaks/actionlint still scan the whole repo. |
| `cache-bun` | boolean | `true` | Set `false` on self-hosted sticky runners (avoids re-downloading ~270 MB). |
| `cache-turbo` | boolean | `true` | Set `false` to skip Turbo local-cache restore/save. |

| Secret | Required | Notes |
|--------|----------|-------|
| `gitleaks-license` | no | Only for gitleaks org/enterprise features. |
| `GITHUB_TOKEN` | — | Provided automatically to the called workflow. |

Requires these root scripts in the consumer: `check`, `typecheck`, `knip`,
`test`, `build`. (`bun run check` is `ultracite check` in all current
consumers.) The Bun version comes from your `package.json`, so it must declare
`packageManager` (`"bun@1.3.14"`) or `engines.bun` — otherwise setup-bun only
warns and installs the latest Bun.

`knip` is required and has no opt-out input — as of v2.0.0 a repo without a
`knip` script fails CI. Expect to tune `knip.json` before adopting: knip
reports unused files, exports and dependencies, and its first run on an
established repo is noisy (framework conventions and dynamic imports read as
false positives). Stay on v1 until that pass is done.

Unlike the `quality` composite, this workflow does **not** fall back to the
bundled typos/gitleaks configs and exposes no config-path inputs: typos and
gitleaks use their own auto-discovery (repo-local config, else their built-in
defaults). Use the composite if you want the bundled fallback or an override.

## Composite: `setup`

Sets up Bun (and optionally Node), optionally restores the Turbo and Bun
caches, and runs a frozen install. Assumes the repo is already checked out.

```yaml
- uses: actions/checkout@<sha>
- uses: howard86/actions/setup@<sha> # v2.0.0
  with:
    node-version: "24"   # optional
    # Skip GHA Bun cache on self-hosted — local ~/.bun already persists and a
    # 270 MB restore is slower than a warm local install.
    cache-bun: ${{ runner.environment != 'self-hosted' }}
```

| Input | Default | Notes |
|-------|---------|-------|
| `node-version` | `""` | Empty skips Node setup. |
| `working-directory` | `"."` | Directory holding `package.json` / `bun.lock`. The Bun version is read from that `package.json` (`packageManager` / `engines.bun`). |
| `cache-bun` | `"true"` | Restore/save `~/.bun/install/cache`. Set `"false"` on sticky self-hosted runners. |
| `cache-turbo` | `"true"` | Restore/save `.turbo`. Turbo key is lockfile + turbo config + ref (not `github.sha` or package manifests — Turbo hashes its own task inputs). |
| `expect-turbo-remote-cache` | `"false"` | Set to `"true"` on self-hosted runners that require `TURBO_API` and `TURBO_TOKEN`. Setup warns if either setting is missing. |

## Composite: `quality`

Spell-check (typos) + secret scan (gitleaks) + workflow lint (actionlint). Uses a
repo-local config when present (`_typos.toml`/`typos.toml`/`.typos.toml`,
`.gitleaks.toml`/`gitleaks.toml`), otherwise the bundled default in
`quality/configs/`. **Check out with `fetch-depth: 0`** so gitleaks can scan
history.

Gitleaks 8.30.1 prints redacted findings in the job log and fails the check
when it finds secrets. Actionlint findings print to the job log as
`file:line:col`. Actionlint 1.7.12, ShellCheck 0.11.0, Pyflakes 3.4.0, and
CPython 3.14.10 are installed under the runner's temporary directory from
checksum-pinned upstream assets. The temporary Python runtime runs Pyflakes
in isolation.
ShellCheck warnings and informational findings are logged and the gate passes
when those are the only findings. The linters support Linux x64 and arm64
runners with glibc.

```yaml
- uses: actions/checkout@<sha>
  with:
    fetch-depth: 0
- uses: howard86/actions/quality@<sha> # v2.0.0
```

| Input | Required | Default | Notes |
|-------|----------|---------|-------|
| `github-token` | no | `""` | Unused compatibility input retained for existing callers. |
| `gitleaks-license` | no | `""` | Unused compatibility input retained for existing callers. |
| `typos-config` | no | `""` | Override config path. |
| `gitleaks-config` | no | `""` | Override config path. |

## Runner-local tools

`CI_TOOLS_DIR` defaults to `/opt/ci-tools`. The `quality` composite verifies
local archives in `$CI_TOOLS_DIR/archives` using their exact upstream
filenames and pinned SHA-256 checksums. Missing or corrupt archives use the
upstream download path. The `setup` composite copies
`$CI_TOOLS_DIR/bun/<version>/bun` when `packageManager` pins the exact Bun
version. The pinned setup-bun action handles other version requests.

## Repo layout

```
setup/action.yml              composite: Bun/Node setup + caches + install
quality/action.yml            composite: typos + gitleaks + actionlint
quality/configs/              bundled fallback typos.toml / gitleaks.toml
.github/workflows/ci.yml      reusable full-CI workflow
.github/workflows/test.yml    self-test: runs the above against fixtures/minimal
.github/workflows/release-please.yml   cuts vX.Y.Z tags + releases
fixtures/minimal/             tiny Bun + Turbo workspace for the self-test
```

## Releasing

Conventional-commit to `main`; release-please opens a release PR. Merging it
tags `vX.Y.Z` and publishes a GitHub release. Consumers' updaters then pick up
the new SHA.

**Dependabot is release-worthy here.** Merging a Dependabot PR (or any other
`chore` on `main`) is a push to `main`, so release-please re-runs. `chore`
commits are a **visible** changelog section (not hidden), so a deps-only cycle
still opens/updates a patch Release PR — consumers get a new tag for the
bumped action pins.
