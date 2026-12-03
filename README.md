<p align="center"><img src="assets/icon-256.png" width="128" height="128" alt="Cowbell icon"></p>

# Cowbell

**Stop checking your Claude Code sessions. Listen to them.**

Run five sessions, look away, and hear each one as it finishes: *"acme api, auth refactor.
Tests pass, ready for review."* When a session is waiting for your approval, a chime tells you
so you don't come back 20 minutes later to find it stuck. Hold two keys to talk back.

- **Local voice.** Kokoro-82M on MLX, on your Mac. About 0.1–0.4 s to first sound. No API key, no cost.
- **Local ears.** Whisper large-v3-turbo transcribes push-to-talk on your Mac.
- **One honest catch:** it needs an Apple Silicon Mac. No Intel, Linux or Windows yet.

Built for running 5–10 sessions at once in [herdr](https://herdr.dev), and it works without herdr too.

> **What leaves your Mac:** speech and transcription never do. Two optional steps use your
> Claude Code plan, so their text goes to Anthropic like any Claude Code prompt: spoken summaries
> of long replies and dictation cleanup. Turn them off with `"summary": "first_part"` and
> `"dictation_cleanup": "none"`.
>
> An independent project. It isn't affiliated with or endorsed by Anthropic. Claude and Claude
> Code are trademarks of Anthropic.

## What you hear
- **Each finished reply**, starting with the project and session: "acme api, auth refactor. …"
- **Long replies (600+ characters):** a 2–3 sentence spoken summary, written by Claude Code
  (Haiku, on your plan, about 3–6 s), then "There's more." If that fails, the first part is read.
- **"needs your approval" / "has a question"** when a session is waiting on you. Claude Code sends
  these after about 6 s without typing.
- **API errors:** "billing service stopped with an error: rate limit."
- **Background agents** finishing after a session went quiet: one line.
- **Sound cues** before the words: chime = needs you, tick = done, low tone = failed.

Replies from different sessions wait their turn. A session's newer reply replaces its own
waiting one. Typing in a session silences that session only. Each project can have its own voice.

## Talk back (push-to-talk, like Wispr Flow)
- **Hold Control+Option** and speak. When you release, the text is typed where you are:
  - in kitty, into the herdr pane you're looking at, without pressing Enter;
  - in any other app, pasted at your cursor. This needs Accessibility permission once; until
    you grant it, the text is copied and you press ⌘V.
- **Hold Control+Option+Shift** and speak to reply straight to the session that last spoke.
  The text is submitted, and you hear "Sent to …".
- **The pill:** a black pill at the bottom of the screen. Ten bars follow your voice (smoothed:
  fast rise, slow fall, redrawn every display frame), then a wave and spinner while it's working,
  then a tick. It springs in and fades out; only the pill changes size, never its window.
- **Speech pauses** while you talk.
- **Pressing any other key** while holding Control+Option cancels, so the hotkeys below still work.
- **How it works:** Whisper large-v3-turbo (4-bit, about 440 MB) transcribes on your Mac in about
  1 s. Claude Code (Haiku) then cleans it up in about 2 s: it removes fillers, applies "no wait, I mean…"
  and fixes misheard project names from `dictation_vocabulary` and your project list. It never
  swaps one name for another. Set `"dictation_cleanup": "none"` to skip that step.

## Hotkeys (any app) and the menu bar icon
| Control + Option + | Action |
|---|---|
| S | Skip what's being read |
| X | Stop and clear the queue |
| R | Read the full reply after a summary |
| L | Replay the last reply |
| J | Jump to the session that spoke (focuses its herdr pane) |
| C | Catch me up: the latest unheard reply from each session |
| F | Focus mode: only things that need you; replies wait |
| M | Mute / unmute the project that just spoke (alerts still come through) |
| = / - | Faster / slower |

The menu bar icon is the Cowbell mark: a pill with four voice bars inside, the same shape as
the dictation pill. The bars move while it speaks, follow your voice while you dictate, pulse while it's working, turn to dots in
focus mode and to a pause sign on a call. A number next to it counts what's waiting.

**Click it** for the panel. It has two tabs, **Voice** (the default) and **Dictation**.

The **Voice** tab:
- **Now playing:** the text with the current sentence highlighted, progress, and skip, stop,
  full reply, replay and jump.
- **Up next:** the queue. Hover over an item to play it now or drop it.
- **Sessions:** every session that has spoken in the last 12 hours, marked new, needs you, working,
  error or heard. Click one to jump to it; hover over it to mute or unmute its project.
- **Recent:** the last 15 things it said, with search. Click one to play it again, play the full
  reply, read it in a window, copy it or jump to it.
- **Header:** speed and focus mode.

The **Dictation** tab shows everything you've said, newest first, kept across restarts (the last 100):
- **What was typed:** the final text, and where it went: typed into a terminal pane, sent to a
  session, or pasted into an app.
- **What it heard:** click a dictation to see the words before cleanup, and copy either version.
- **Today's count** and a search box.

**Right-click it** for the classic menu with every action.
While any app uses the microphone (a call, dictation), nothing is spoken. Afterwards you hear
"While you were on a call, N updates came in."

From a terminal: `cowbell skip|stop|more|replay|jump|catchup|focus|mute|faster|slower|status`.

## Install
Needs an Apple Silicon Mac, Python 3.11 and Xcode command line tools (swiftc). The voice needs
Claude Code. herdr is optional; without it you lose session names and jump.

```sh
git clone https://github.com/VedangP57/cowbell.git && cd cowbell
./install.sh                    # everything: the voice and dictation
./install.sh --only voice       # just hear your sessions (no Whisper model)
./install.sh --only dictation   # just push-to-talk dictation, in any app (no voice model, no hooks)
```

Every option includes the menu bar icon and the Control+Option keys. To add the other part later,
run `./install.sh` again. Dictation without Claude Code installed skips the AI cleanup and types
exactly what Whisper heard.

Coming from the old **claude-voice**? Run `./install.sh` from here. It moves your settings, models and history over once, replaces the old hooks and services, and asks for the microphone once more.

`install.sh` is safe to re-run. It does the following:
- Creates a venv and downloads the Kokoro model (about 330 MB) into `~/.local/share/cowbell`.
- Links the code there from this repo, so edits here go live after a restart.
- Builds the Swift helper and signs it with a local certificate, made once and kept in its own
  keychain in `~/.local/share/cowbell`. macOS then keeps the microphone permission across rebuilds.
- Starts two launchd agents.
- Adds the hooks to `~/.claude/settings.json`, backing it up first and adding each hook only once.

After editing code: `launchctl kickstart -k gui/$UID/local.cowbell` (or `…-helper` after
editing `hotkeys.swift`, which also needs `./install.sh` to rebuild).

## Settings: `~/.local/share/cowbell/config.json`
Picked up on the next message; no restart needed. Starts from `config.example.json`.
- `project_voices`: project folder name → voice. Other projects get one from `voice_pool`.
  - Female US voices: af_heart, af_bella, af_nicole, af_sarah, af_kore, af_aoede, af_nova, af_sky.
  - British voices: bf_emma, bf_isabella, bf_alice, bf_lily.
  - Male voices: am_*, bm_*.
- `summary`: `"claude"` (Claude Code summary) or `"first_part"` (no AI). Also `summary_min_chars`
  and `summary_model`.
- `short_version`: `false` reads every reply in full.
- Dictation: `dictation`, `dictation_cleanup` ("claude" or "none"), `dictation_vocabulary`, `terminal_bundle_id`.
- Other settings: `speed`, `sound_cues`, `say_session_name`, `quiet_during_calls`,
  `announce_needs_you`, `announce_subagents`, `focus_mode`, `muted_projects`, `terminal_app`.

## How it fits together
| Piece | Role |
|---|---|
| `speak.sh` | Claude Code hook for Stop, StopFailure, Notification, PreToolUse (AskUserQuestion) and SubagentStop. Adds the project (git repo name, so worktrees say the repo) and the herdr pane and title, then sends JSON to the service's Unix socket. Falls back to macOS `say` if the service is down. |
| `cowbell` | Sends commands to the service. Also the UserPromptSubmit hook. |
| `daemon.py` | Keeps Kokoro loaded. Holds the queue and focus, mute and catch-up state. Asks Claude Code for summaries (`claude -p`, hooks, tools and MCP off). Plays sound cues. Writes `status.json` for the menu bar. Speaks sentence by sentence so audio starts fast. |
| `hotkeys.swift` → `Cowbell.app` | Menu bar app with global hotkeys (Carbon RegisterEventHotKey, no permissions needed). Detects calls by asking Core Audio whether any app is recording from a microphone. Push-to-talk records with AVAudioEngine and shows the pill; the service transcribes. Built as an app bundle so macOS can ask for the microphone. |

## If a session is silent
1. Its pane may have `CLAUDE_CONFIG_DIR` set, so it never reads `~/.claude` hooks. Run
   `unset CLAUDE_CONFIG_DIR && claude`.
2. Check the log, `~/.local/state/cowbell/daemon.log`, which records every queued and spoken item.
3. Restart the services with `launchctl kickstart -k gui/$UID/local.cowbell` and `…-helper`.

## Uninstall
```sh
launchctl bootout gui/$UID/local.cowbell; launchctl bootout gui/$UID/local.cowbell-helper
rm ~/Library/LaunchAgents/local.cowbell*.plist ~/.local/bin/cowbell   # the app lives in ~/.local/share/cowbell
security delete-keychain ~/.local/share/cowbell/signing.keychain-db   # the local signing certificate
rm -rf ~/.local/share/cowbell ~/.local/state/cowbell
```
Then remove the `cowbell` hooks from `~/.claude/settings.json`. The installer leaves
`settings.json.backup-*` files in `~/.local/share/cowbell`, so copy one out before deleting that folder.

## License and credits
MIT, see `LICENSE`. The models are downloaded at install time and keep their own licenses:
[Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) (Apache 2.0) and
[Whisper](https://github.com/openai/whisper) (MIT), run with [MLX](https://github.com/ml-explore/mlx).
Issues and pull requests are welcome.
