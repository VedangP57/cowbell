# Changelog

All notable changes to Cowbell. Versions follow [semantic versioning](https://semver.org).

## 0.1.3 — 2026-12-04

- The dictation pill shows over full-screen apps again. After the helper had run for about a day, its
  one long-lived pill window stopped appearing over full-screen apps (a restart fixed it). The pill is
  now a fresh window each time, and the log says whether macOS actually put it on screen.
- Replies no longer go silent when an output device is replugged. A device the service already knew by
  name could fail to open on every reply until a restart. A failed open now restarts the service once,
  and not again within two minutes, so a broken device can't cause a restart loop.

## 0.1.2 — 2026-12-03

- Fixes crackly, papery speech in 0.1.1. To follow the current output device, 0.1.1 restarted the audio
  library before every item, and after three restarts every item crackled until the service restarted.
  Cowbell now keeps one output stream per device and reads the current device from macOS directly.
  A device plugged in after start restarts the service instead.
- The log records playback gaps for each item.

## 0.1.1 — 2026-12-03

- Words start sooner: the first sentence is generated while the cue plays, and the tick no longer
  carries half a second of silence. The cue sounds at once and the words follow in about 0.2–0.5 s.
- If macOS hasn't allowed Input Monitoring, Cowbell says so (in the pill and the panel) instead of
  silently ignoring ⌃⌥. The README explains how to allow it.
- The Dictation tab says "Copied" when the text was only copied because Accessibility is off.
- Speech follows the current audio output, so headphones plugged in later are used.
- Push-to-talk can no longer leave speech stuck on hold, and says when the microphone gave no sound.
- The release script refuses to publish the checksum of a failed download, or a branch not built on main.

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
