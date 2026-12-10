# How the release workflow works

A block-by-block walkthrough of `.github/workflows/release.yml`.
Read top to bottom; each section is one block of the file in the
order it appears.

---

## 1. `name` and `on` — when this workflow runs

```yaml
name: release

on:
  push:
    branches:
      - release
```

`name` is only the label shown in the Actions tab. `on` is the
trigger. It says: "run this workflow when a push happens, but only
when the push lands on the branch called `release`."

A push to `main` does not run it. A push to a feature branch does
not run it. Pushing a tag does not run it. The only thing that
starts this workflow is `git push` while you are on the `release`
branch.

That is the whole design: **a push to `release` is a release.**

## 2. `permissions` — what the workflow is allowed to do

```yaml
permissions:
  contents: write
```

GitHub Actions runs with almost no power by default. This line
grants exactly one thing: the ability to write to this
repository's *contents* — which covers creating a git tag and
creating a GitHub Release with files on it.

Without this line the later `git push origin v0.1.4` and the
release-publishing step would be refused. With it, everything the
workflow needs is allowed, and nothing more.

## 3. `jobs:` and `gate` — the first job and its verdict box

```yaml
jobs:
  gate:
    runs-on: ubuntu-latest
    outputs:
      proceed: ${{ steps.decide.outputs.proceed }}
      version: ${{ steps.decide.outputs.version }}
```

`jobs:` is where the work actually happens; everything above it was
timing and permissions. There are two jobs: `gate` and `release`.

`gate` is the bouncer: it decides whether a release should happen
at all. If it concludes the version is already shipped, the
`release` job never starts — no six parallel builds, no noise.

`runs-on: ubuntu-latest` rents a fresh, blank Linux VM. The
workflow is stateless: this machine knows nothing about any
previous run. Everything it needs (code, toolchain, verdict from
the gate) must be brought onto it by the steps that follow. The
`release` job later rents SIX of these — one per platform — but
each is a complete, separate VM.

`outputs:` is the only channel between jobs, because the machines
are isolated. The gate job fills two slots:

- `proceed` — `true`/`false`: build or not
- `version` — the version string, stamped into the binary later

The `${{ steps.decide.outputs.proceed }}` expression means: take
whatever the step named `decide` wrote to its output. That is how
the bouncer's verdict reaches the `release` job, which reads it
via `needs: gate` + `if: needs.gate.outputs.proceed == 'true'`.

## 4. Step 1 of the gate — `checkout` — putting the code on the machine

```yaml
steps:
  - name: Checkout source
    uses: actions/checkout@v4
    with:
      fetch-depth: 0
```

A `step` is one line of the job's to-do list. Steps run top to
bottom; any step that exits non-zero stops the job (red).

Two kinds of steps:

- `uses: actions/checkout@v4` — run a pre-made, published action
  (a pinned program that knows how to clone this repo onto the
  machine, authenticated with the workflow token).
- `run: <shell>` — run your own script. All custom steps
  (`Decide`, `Build`, `Package`) are this kind.

If you replicate this on your own runner, checkout is the first
thing to verify: does this machine have network access and
credentials to clone the repo? Everything else can be faked in a
test; checkout cannot.

`fetch-depth: 0` — by default checkout clones only the last
commit (a shallow clone: fast and small). The `Decide` step needs
the previous release tag in history to compute "what changed
since the last release," so it needs the full history. Depth 0
means "all of it." Cost: a slower clone; negligible for a small
repo.

After this step, the machine has the repo plus its full git
history. Only now can later steps run `git log`, read the
`version` file, and build anything.

## 5. Step 2 of the gate — `Decide` — the verdict

`name` is the UI label; `id: decide` is the handle block 3's
`outputs:` box references (`steps.decide.outputs.*`). The step is
one decision tree:

```
read version        → not X.Y.Z?       → FAIL (red job)
is it already out?  → yes              → skip (green, "nothing to do")
write notes
create + push tag
say proceed=true    → BUILD IT
```

Every path ends by writing into the outputs box; that is the
contract the `release` job reads.

### 5a. `set -euo pipefail` — script safety rules

- `-e` — stop on the first failing command.
- `-u` — using an unset variable is an immediate error (this is
  what killed the job when `GITHUB_TOKEN` was referenced as an
  env var: the variable simply does not exist on modern
  runners).
- `pipefail` — a failure anywhere inside `a | b` fails the
  pipeline, not just the last command.

Where a command is *expected* to fail sometimes (the release-
lookup curl, `git describe` when no tag exists yet), the script
opts out for that line with `|| true` and inspects the result
itself.

### 5b. Reading and validating the version

```sh
version="$(tr -d '[:space:]' < version)"
```

Reads the `version` file, strips all whitespace (files end with a
newline; `"0.1.4\n"` ≠ `"0.1.4"`), and stores the clean string in
a variable.

```sh
if ! printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
```

`grep -Eq` = "does it match, quietly?" The pattern is: digits,
dot, digits, dot, digits, and nothing else. The leading `!`
inverts, so the error branch runs on a *non*-match. Errors are
written as `::error::...` (rendered red in the job summary) to
stderr, then `exit 1` stops the job. This is the guard against
shipping a version named `0.1` or `0.1.4-beta`.

### 5c. "Already released?" — the skip

```sh
exists="$(curl -sL -o /dev/null -w '%{http_code}' \
  -H "Authorization: Bearer ${{ github.token }}" \
  "https://api.github.com/repos/${GITHUB_REPOSITORY}/releases/tags/v$version" || true)"
```

Asks the GitHub API one question: "does release `v<version>`
exist?" `-o /dev/null` discards the body; `-w '%{http_code}'`
prints the status instead. **200** = exists, **404** = not yet.

- `${{ github.token }}` — the temporary token from block 2,
  injected by expression. It is a secret, not an env var (the
  old `GITHUB_TOKEN` env var is deprecated on Actions runners;
  referencing it under `set -u` aborts the script).
- `${GITHUB_REPOSITORY}` — pre-filled (`owner/repo`), so the
  workflow never hardcodes its own address.
- `|| true` — a 404 is the expected answer most of the time;
  without this, `-e` would kill the step on it.

On 200 the step writes `proceed=false` + the version to
`$GITHUB_OUTPUT` and exits 0: a green "nothing to do" run.
`$GITHUB_OUTPUT` is a special file GitHub created; any
`key=value` line written to it becomes a step output — that is
how `steps.decide.outputs.proceed` gets its value.

### 5d. Writing the release notes

```sh
if [ -f RELEASE_NOTES.md ]; then
  cp RELEASE_NOTES.md notes.md
```

Escape hatch: a committed `RELEASE_NOTES.md` wins, verbatim.

Otherwise, auto-generate:

```sh
prev_tag="$(git describe --tags --abbrev=0 HEAD 2>/dev/null || true)"
```

`git describe --tags --abbrev=0 HEAD` walks backwards from the
current commit and returns the nearest tag — i.e. the previous
release (`v0.1.3`). Fails (→ empty, via `|| true`) when no tag
exists anywhere.

```sh
{
  echo "## $version"
  echo
  if [ -n "$prev_tag" ]; then
    git log "${prev_tag}..HEAD" --pretty='- %s'
  else
    git log -20 --pretty='- %s'
  fi
} > notes.md
```

`git log v0.1.3..HEAD` lists the commits *between* the old tag
and now — "what changed since the last release" — one bullet per
commit subject. No previous tag (first release): last 20
commits. Everything is written to `notes.md`.

**Ordering matters:** the notes are generated *before* the new
tag is created. `git describe` finds the previous tag by walking
back; if `v0.1.4` already existed, it would find *ourselves* and
the notes would be empty.

### 5e. Creating and pushing the tag

```sh
git -c user.name="github-actions[bot]" -c user.email="..." tag "v$version"
git push origin "v$version"
```

`git tag` makes the label locally; `git push origin` publishes
it. The `-c` flags set a one-off author identity for the tag
object only (no config touched) so releases are attributed to
the bot, not to the human who bumped the version.

**Why the tag is created here, in the gate, not in the matrix:**
the six build jobs run on six separate machines; if each tried
to create the tag, five of six would race and fail. One gate
job, one tag push, no race.

### 5f. Handing the verdict forward

```sh
echo "proceed=true" >> "$GITHUB_OUTPUT"
echo "version=$version" >> "$GITHUB_OUTPUT"
```

Same mechanism as the skip path. The release job now has:
`needs.gate.outputs.proceed` (whether to run) and
`needs.gate.outputs.version` (what to stamp and name) — it
never reads the `version` file itself.

## 6. Step 3 of the gate — `Upload notes`

```yaml
      - name: Upload notes
        if: steps.decide.outputs.proceed == 'true'
        uses: actions/upload-artifact@v4
        with:
          name: release-notes
          path: notes.md
```

Puts `notes.md` into the run's artifact cabinet (see §7 for who
picks it up). The `if:` guard means: on a skipped run there is
no notes file, and there is nothing to upload.

## 7. Where the notes travel: artifact cabinet → release page

The notes do not go straight to the release. They make one
detour through GitHub's **artifact storage** (a file cabinet
attached to the workflow run):

```
gate job (machine A)                     release job (machine B)
─────────────────────                    ───────────────────────
Decide: writes notes.md
       "Upload notes" step:
        actions/upload-artifact@v4
        → notes.md stored as run artifact
                                     "Download notes" step:
                                      actions/download-artifact@v4
                                      → notes.md back on disk
                                     "Publish to GitHub Release":
                                      body_path: notes.md
                                      → file contents become the
                                        release description
```

Why the detour: the gate computed the notes once; re-running
that logic on six build machines would mean six copies that
could drift. One computation, one shared copy.

The final destination is `body_path: notes.md` in the
publish step — `action-gh-release` submits the file's contents
as the release page's description ("body").

Later idea (not implemented): pipe the `git log` output through
an LLM to produce prose release notes instead of raw subjects.

## 8. The `release` job — six parallel builds

```yaml
  release:
    runs-on: ubuntu-latest
    needs: gate
    if: needs.gate.outputs.proceed == 'true'
    strategy:
      fail-fast: false
      matrix:
        include:
          - goos: linux
            goarch: amd64
          # ... six platform/arch pairs total
```

- `needs: gate` — this job may only start after the gate
  finished.
- `if: ... proceed == 'true'` — and only when the gate's
  verdict box says build. A skipped run gets six "skipped"
  jobs, no machines rented.
- `strategy.matrix` — six rows, six jobs, all at once. Each
  job gets its own `matrix.goos` / `matrix.goarch` values; the
  same step list runs once per row.
- `fail-fast: false` — one platform failing does not cancel
  the other five; every buildable artifact still ships.

Because the machines are separate, everything the gate learned
arrives only via the outputs box (version) and the artifact
cabinet (notes).

## 9. Steps of the release job

**Checkout + setup-go** — same as the gate, except `setup-go`
installs the Go toolchain pinned in `go.mod`
(`go-version-file: go.mod`), and there is no `fetch-depth: 0`
(the builds need no history). The download-notes step retrieves
`notes.md` from the artifact cabinet onto this machine.

**Build** — one `go build` cross-compiling for this job's
platform:

```sh
GOOS=darwin GOARCH=arm64 CGO_ENABLED=0 go build \
  -trimpath -ldflags "-s -w -X main.Version=${{ needs.gate.outputs.version }}" \
  -o dist/gitai ./cmd
```

- `GOOS`/`GOARCH` as env vars: Go compiles *for that platform*
  even though the runner is Linux — one Linux machine produces
  all six binaries. This is cross-compilation; it works because
  the binary is pure Go.
- `CGO_ENABLED=0`: no C compiler, no shared libraries → the
  binary is fully static and runs on any matching OS without
  system dependencies.
- `-ldflags "-X main.Version=0.1.4"`: overwrites the `Version`
  variable in `cmd/main.go` at link time. The version comes from
  the gate's outputs, so all six binaries agree.
- `-trimpath -s -w`: strip build-machine paths and debug
  symbols — smaller, reproducible.

**Package** — wrap the binary in the platform's archive format:
`.tar.gz` for linux/darwin, `.zip` for windows. The archive is
written at the workspace root, never inside `dist/`: some tar
implementations process `-C` (change directory) *before*
opening the archive file, so an archive path inside the
`-C` target "does not exist."

Naming: `gitai_<version>_<goos>_<goarch>.<ext>` — e.g.
`gitai_0.1.4_darwin_arm64.tar.gz`. Self-describing and
sortable.

**Publish** — `softprops/action-gh-release@v2`:

```yaml
with:
  tag_name: v${{ needs.gate.outputs.version }}
  body_path: notes.md
  files: gitai_*_<goos>_<goarch>.*
```

The first matrix job to reach this step *creates* the release
under the tag the gate pushed; the other five just add their
file to it. Result: one release, six assets, auto-generated
description.
