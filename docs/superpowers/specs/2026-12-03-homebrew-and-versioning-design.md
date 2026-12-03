# Homebrew install and versioning: design (short)

**Intent.** Let anyone install Cowbell with one Homebrew command and know which version they run,
so the public launch has a normal install and update path.

**Goals**
- `brew install vedangp57/cowbell/cowbell && cowbell setup`.
- Updating: `brew upgrade cowbell && cowbell setup`.
- Semantic versions starting at 0.1.0, one `VERSION` file, `cowbell --version`, `CHANGELOG.md`,
  git tags and GitHub releases.
- One release script: it tags, publishes the release and updates the formula.

**Non-goals:** homebrew-core (not eligible yet), a cask or prebuilt notarized app (needs a paid
Apple Developer ID), Intel or Linux.

**Anti-goals:** Homebrew must not touch the user's home folder during `brew install`. Two
setup code paths that drift apart.

**Constraints**
- Setup has to download 770 MB of models, sign the helper app locally, load launchd agents
  and edit `~/.claude/settings.json`. Homebrew forbids all of this at install time, so it lives
  in `cowbell setup`.
- Code links must survive upgrades. Point them at Homebrew's stable `opt` path, not the
  versioned Cellar path.
- The repo must be public for the tap and the tarball to download.

**Approaches**
1. **Own tap + `cowbell setup` (picked).** Works today, and is the usual first step.
2. homebrew-core: rejected, the project is too new to be accepted.
3. Cask with a prebuilt app: rejected, it needs a Developer ID and notarization.

**The how (decided)**
- `install.sh` reads its source folder from `COWBELL_SOURCE` when set, otherwise from its own
  folder. `cowbell setup [--only …]` runs that `install.sh`, so git-clone and Homebrew share
  one path.
- Formula `cowbell.rb` in public repo `VedangP57/homebrew-cowbell`:
  - It installs the source to `libexec`, with a `bin/cowbell` wrapper that sets
    `COWBELL_SOURCE=opt_libexec`.
  - It depends on `python@3.11`, `arch: :arm64` and macOS 15 or later (for `/usr/bin/jq`).
  - A caveat tells the user to run `cowbell setup`.
- `scripts/release.sh X.Y.Z`:
  - It checks that `CHANGELOG.md` has an entry and the tree is clean, then writes `VERSION`,
    commits and tags `vX.Y.Z`.
  - It pushes, and creates the GitHub release from the changelog entry.
  - It downloads the tarball, computes its sha256, and updates and pushes the formula.

**Left to the builder:** formula test block, exact wording of the caveats.
