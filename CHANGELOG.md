# Changelog

All notable changes to Cowbell. Versions follow [semantic versioning](https://semver.org).

## 0.1.0 — 2026-12-03

First public release.

- Every finished Claude Code reply is read aloud by a local Kokoro voice, starting with the project
  and session name. Long replies are summarized.
- Cowbell's own double-strike bell when a session needs your approval or has a question, a tick
  when it's done, and a low tone when it fails.
- Push-to-talk dictation with local Whisper (⌃⌥), and replies sent straight to the last session (⌃⌥⇧).
- A menu bar panel with Voice and Dictation tabs, and global hotkeys.
- Install everything, or just the voice or just dictation (`--only`).
- Homebrew install (`brew install vedangp57/cowbell/cowbell && cowbell setup`) and `cowbell --version`.
