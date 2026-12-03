# Homebrew install and versioning: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `brew install vedangp57/cowbell/cowbell && cowbell setup` installs a versioned Cowbell.

**Architecture:**
- `install.sh` learns `COWBELL_SOURCE`, and `cowbell` gains `setup` and `--version`.
- A release script tags the version, publishes the release and updates a formula in the tap
  repo `VedangP57/homebrew-cowbell`.

**Tech Stack:** zsh, Homebrew formula (Ruby), gh CLI.

**Spec:** `docs/superpowers/specs/2026-12-03-homebrew-and-versioning-design.md`

## Global Constraints
- Tap: `VedangP57/homebrew-cowbell`, formula `Formula/cowbell.rb`. Install command:
  `brew install vedangp57/cowbell/cowbell`.
- First version is `0.1.0`. Tags look like `v0.1.0`.
- Formula: `depends_on arch: :arm64`, `depends_on macos: :sequoia`, `depends_on "python@3.11"`.
- `brew install` writes nothing outside the Homebrew prefix.
- Code links point at `opt_libexec`, never at the Cellar path.

## File Structure
- `VERSION`: the one place the version number lives.
- `CHANGELOG.md`: what changed, per version. The release notes come from here.
- `cowbell`: the command people run. Gains `setup` and `--version`.
- `install.sh`: the setup itself, shared by clones and Homebrew. Reads `COWBELL_SOURCE`.
- `scripts/release.sh`: tags, publishes and updates the formula.
- `tests/verify.sh`: the checks.
- `README.md`: the install instructions.
- Tap repo `Formula/cowbell.rb`: the Homebrew formula.

## Review Focus
1. `cowbell setup --only voice` passes the flag through to `install.sh` (Task 1 test).
2. A clone with no `COWBELL_SOURCE` still links to the clone (Task 1 test).
3. `brew upgrade` followed by `brew cleanup` must not break the links. The wrapper sets
   `COWBELL_SOURCE` to the `opt` path (Task 3 checks the wrapper text).
4. `cowbell --version` works in a clone and under Homebrew (Task 1 and Task 3 tests).
5. A release with no changelog entry, or with uncommitted changes, must refuse before tagging
   (Task 2 test).

---

### Task 1: version, `cowbell --version`, `cowbell setup`, `COWBELL_SOURCE`

**Files:**
- Create: `VERSION` (contains `0.1.0`) and `CHANGELOG.md` (with a `## 0.1.0` entry).
- Modify: `install.sh:13` to `REPO=${COWBELL_SOURCE:-${0:A:h}}`.
- Modify: `cowbell`:
  - add `--version|version` (prints `cowbell $(<$SRC/VERSION)`) and
    `setup) exec $SRC/install.sh "${@:2}"`;
  - `SRC=${COWBELL_SOURCE:-${0:A:h}}`;
  - update the usage line.
- Modify: `config.example.json`: change `dictation_vocabulary` to
  `["Claude Code", "PR", "GitHub", "TypeScript", "herdr"]`.
- Test: `tests/verify.sh`.

**Interfaces:** Produces `COWBELL_SOURCE` (an env var naming the source folder), plus
`cowbell setup [--only voice|dictation]` and `cowbell --version`.

- [ ] **Step 1: Add checks to `tests/verify.sh`**
  - `ok "cowbell --version"` when `$REPO/cowbell --version` prints exactly `cowbell $(<$REPO/VERSION)`.
  - `ok "setup forwards to install.sh"` when, with `COWBELL_SOURCE` set to a temp dir holding a
    stub `install.sh` that echoes its arguments, `cowbell setup --only voice` prints `--only voice`.
  - `ok "install.sh honours COWBELL_SOURCE"` when `grep -F 'REPO=${COWBELL_SOURCE:-${0:A:h}}' install.sh` matches.
- [ ] **Step 2: Run `zsh tests/verify.sh`. Expect 3 FAILs.**
- [ ] **Step 3: Make the changes listed under Files.**
- [ ] **Step 4: Run `zsh tests/verify.sh`. Expect everything to pass.**
- [ ] **Step 5: Commit with the message "Version 0.1.0, cowbell setup and --version".**

### Task 2: `scripts/release.sh X.Y.Z`

**Files:** Create `scripts/release.sh`. Test: `tests/verify.sh`.

**Interfaces:**
- Consumes `VERSION` and `CHANGELOG.md` from Task 1.
- Produces `scripts/release.sh X.Y.Z [--dry-run]`: exit 0 on success, 1 when it refuses.

**Behaviour, in order:**
1. Refuse (exit 1) unless the argument matches `^[0-9]+\.[0-9]+\.[0-9]+$`, the tree is clean,
   `CHANGELOG.md` has `## X.Y.Z`, and tag `vX.Y.Z` doesn't exist yet.
2. Write `VERSION`, commit "Release X.Y.Z" and tag `vX.Y.Z`.
3. Push the branch and the tag to remote `public`.
4. Run `gh release create vX.Y.Z --notes` with the changelog section.
5. Download `https://github.com/VedangP57/cowbell/archive/refs/tags/vX.Y.Z.tar.gz` and take its sha256.
6. Clone the tap to a temp dir, rewrite the `url`/`sha256`, then commit and push.

`--dry-run` stops after step 1 and prints `ok`.

- [ ] **Step 1: Add checks to `tests/verify.sh`**
  - `ok "release refuses a bad version"` when `scripts/release.sh 1.2 --dry-run` exits non-zero.
  - `ok "release refuses a missing changelog entry"` when `scripts/release.sh 9.9.9 --dry-run`
    exits non-zero.
- [ ] **Step 2: Run the suite. Expect 2 FAILs, because the script is missing.**
- [ ] **Step 3: Write the script.**
- [ ] **Step 4: Run the suite. Expect everything to pass.**
- [ ] **Step 5: Commit with the message "scripts/release.sh".**

### Task 3: tap repo + formula, go public, release 0.1.0, README

**Files:**
- Create `Formula/cowbell.rb` and `README.md` in the new tap repo.
- Modify the cowbell `README.md` install section.

**Interfaces:**
- Consumes `COWBELL_SOURCE` and `cowbell --version` (Task 1), and `scripts/release.sh` (Task 2).
- Produces the public install command `brew install vedangp57/cowbell/cowbell`.

**The formula:**
- `desc`, `homepage`, and `url`/`sha256` filled in by the release script.
- `license "MIT"` and the Global Constraints dependencies.
- `install`: copy everything to `libexec`, then write a `bin/cowbell` wrapper:
  `#!/bin/zsh` + `export COWBELL_SOURCE="#{opt_libexec}"` + `exec "#{opt_libexec}/cowbell" "$@"`.
- `caveats`: "Run `cowbell setup` to download the models, sign the app and add the Claude Code hooks."
- `test`: `assert_match version.to_s, shell_output("#{bin}/cowbell --version")`.

- [ ] **Step 1: Re-run the personal-data scan over every commit, then run**
  `gh repo edit VedangP57/cowbell --visibility public --accept-visibility-change-consequences`.
- [ ] **Step 2: Create the public tap repo with the formula, then run `scripts/release.sh 0.1.0`.**
- [ ] **Step 3: Install from the real tap.** Run: `brew install vedangp57/cowbell/cowbell`, then check that `cowbell --version`**
  prints `cowbell 0.1.0` and that `brew test cowbell` passes. Then
  `brew uninstall cowbell && brew untap vedangp57/cowbell`, so the user's install stays
  linked to the clone.
- [ ] **Step 4: Update the README install section to the brew command, with git clone as the**
  alternative. Commit and push.
