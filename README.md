# homebrew-tap

Personal Homebrew tap for reviewed, intentionally pinned machine-bootstrap
packages.

## Add this Tap

```bash
brew tap grantbirki/tap
```

## Install a Formula

Use the fully qualified tap name. Vendored formulae intentionally do not move
with upstream Homebrew metadata.

```bash
brew install grantbirki/tap/bash
```

## Update a Formula

Formulae in this tap are vendored direct roots. They do not move automatically with `homebrew/core`; transitive dependencies still do. Formula and cask updates use a 7-day release cooldown. The explicitly owner-controlled `uninstall` formula and `espresso`, `oneshot`, and `shit` casks may be adopted immediately, but still require exact upstream provenance, checksums, and explicit adoption reasons. See [SECURITY.md](SECURITY.md) before changing a version, checksum, resource, or bottle.

GoReleaser, Git LFS, and llama.cpp are included as tap-qualified, checksum-pinned bootstrap packages. llama.cpp provides local inference and a browser UI; model weights are managed separately.

## Vendor a Formula

Import the direct formula recipe from an exact upstream commit, preserve its
source/resource/bottle checksums, and add its provenance before adding it to
the Brewfile. Do not vendor its transitive dependencies. The complete review
and cooldown workflow is in [SECURITY.md](SECURITY.md).

## Install with Brewfile

Preview the plan, then apply it when ready.

```bash
script/install --dry-run
script/install
```

The installer adds missing Brewfile packages with `brew bundle install --no-upgrade`. It pins this tap's packages, including optional ones you already installed from this tap. A later `brew upgrade` skips those pins. To change a version, commit the reviewed recipe and provenance changes, then run `script/install`. It temporarily unpins each changed package, reinstalls it and restores its pin. Review downgrades and privileged cask hooks in the dry run first.

If another tap already has a package pinned, the installer stops before making changes. Run `script/install --dry-run --no-repoint` to preview the plan while keeping those pins. To switch a package to this tap, review its target version, unpin only that package with `brew unpin`, then run the installer again.

Homebrew still manages transitive dependencies. Pins cannot stop an app's own updater. See [application update settings](SECURITY.md#gatekeeper-and-application-updates).

Homebrew 6 is required. The Brewfile grants trust to its exact tap-qualified
formulae and casks and rejects casks without SHA-256 checksums; it does not
trust the whole tap. If this tap was broadly trusted before Homebrew 6, follow
the one-time migration in [SECURITY.md](SECURITY.md).

`script/bootstrap` only prepares the repo's vendored Ruby dependencies for local
development and CI. Use `script/install` for Homebrew lifecycle management.

Personal casks such as Espresso, OneShot, and Shit are intentionally outside the default Brewfile and preserve macOS quarantine. OneShot and Shit are Apple silicon-only, Developer ID signed, and notarized, so they pass Gatekeeper normally; unsigned releases require manual approval.

## Optional Llama menu bar app

The pinned `llama-app` cask is available separately from `llama.cpp` and stays outside the default Brewfile. Read the [release, telemetry, and update review](docs/llama-app.md) before installing or launching it. The app enables error reporting and can download its own engine; the cask pin does not control those behaviors. Install explicitly with `brew install --cask grantbirki/tap/llama-app` after reviewing those controls.

## Development

Run the same checks used by CI:

```bash
script/lint
script/test
script/provenance check
```

These commands validate shell/Ruby syntax, Homebrew style, formula and cask
parsing, Brewfile policy, direct-root provenance, and exact-SHA GitHub Action
pins. They do not install formulae or casks.

If `homebrew-brew-vulns` is already installed, `script/vulns` runs a live,
high-severity scan of Brewfile formulae and their currently resolved
dependencies. It is intentionally not part of deterministic CI.
