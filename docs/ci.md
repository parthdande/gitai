# How CI works

`.github/workflows/ci.yml` — the check that runs on every change,
independent of the release workflow.

## When it runs

```yaml
on:
  push:
    branches: ['**']
  pull_request:
    branches: [main]
```

Two triggers:

- **any push to any branch** (`**` = wildcard), and
- **any pull request targeting `main`** (this is the one that
  shows up as a required check on the PR).

The release workflow (`.github/workflows/release.yml`) is a
separate file with its own trigger — pushing to `release` runs
*both*: CI checks the code, and the release workflow ships it.

## What it checks

One job (`test`) on a fresh Ubuntu VM:

1. `actions/checkout@v4` — fetch the code.
2. `actions/setup-go@v5` with `go-version: 1.26` — install the
   Go toolchain. (The release workflow pins this via
   `go-version-file: go.mod` instead, so it tracks the repo's
   `go.mod` automatically; here it is a hard-coded major.minor,
   which is enough because CI only compiles/tests, it never
   ships.)
3. `go build ./...` — every package must compile.
4. `go vet ./...` — the standard static-analysis pass: catches
   printf format mismatches, suspicious constructs, and
   struct-tag errors. Cheap, high-value.
5. `go test ./...` — runs every `*_test.go` in the repo.

Current test coverage, by package (37 test functions total):

| package    | files | what the tests cover |
|------------|-------|----------------------|
| `cmd`      | 3     | hook script generation + bail guards, per-repo feature toggles, pre-push ref parsing and report printing |
| `pipeline` | 2     | check-pipeline detection (languages, files, dirs) and run logic (per-directory, end-to-end, tool errors, disabled steps) |
| `git`      | 2     | commit-message sanitization, push-files diffing against remote refs |
| `spinner`  | 1     | spinner rendering, TTY vs non-TTY, stop/elapsed behavior |
| `client`   | 1     | reasoning-strength validation, Muse Glimmer detection, prompt injection |
| `commands` | 1     | hook-mode handler |

No linter (golangci-lint) is configured yet; `go vet` is the
closest built-in substitute.

## What CI is *not*

CI does not create tags, releases, or publish anything. It only
answers "is this code healthy?" The shipping pipeline is the
release workflow, and it is the only place version numbers move.
