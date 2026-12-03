<h1 align="center">
  <img src="assets/icon-256.png" width="112" height="112" alt="Cowbell icon"><br>
  Cowbell
</h1>

<p align="center">
  <b>A bell for your herd.</b><br>
  Cowbell reads your Claude Code sessions aloud and rings when one needs you,<br>
  so you can stop checking them.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#what-you-hear">What you hear</a> ·
  <a href="#talk-back">Talk back</a> ·
  <a href="#hotkeys">Hotkeys</a> ·
  <a href="#settings">Settings</a> ·
  <a href="#how-it-works">How it works</a>
</p>

<p align="center">
  <img alt="MIT license" src="https://img.shields.io/badge/license-MIT-black">
  <img alt="macOS on Apple Silicon" src="https://img.shields.io/badge/macOS-Apple%20Silicon-black">
  <img alt="Works with Claude Code" src="https://img.shields.io/badge/works%20with-Claude%20Code-black">
</p>

<p align="center">
  <a href="https://vedangp57.github.io/cowbell/assets/demo.mp4">
    <img src="assets/demo.gif" alt="Cowbell demo: the panel rings for a session that needs approval, reads replies aloud, and announces a question and a failure" width="800">
  </a>
  <br>
  <sub>Silent preview. <a href="https://vedangp57.github.io/cowbell/assets/demo.mp4"><b>Watch it with sound (34 s)</b></a>, because Cowbell is something you hear.</sub>
</p>

Shepherds hang a bell on every animal so they can tell where it is without looking.
Cowbell does the same for your coding agents. Run five sessions, look at something else, and
hear each one as it finishes:

> *"acme api, auth refactor. Tests pass, ready for review."*

When a session is waiting for your approval, the bell rings, so you don't come back
20 minutes later to find it stuck. Hold two keys and talk to answer it.

- **Hear every session.** Each reply is read aloud, starting with its project and session name.
  Long replies become a short spoken summary.
- **Know when you're needed.** A double cowbell strike means a session needs you, a tick that it's
  done, a low tone that it failed. Focus mode stays quiet until something needs you.
- **Talk back.** Hold ⌃⌥ and speak, and the words are typed where you are. Add ⇧ to send them
  straight to the session that just spoke.
- **A voice that runs on your Mac.** Kokoro and Whisper run locally on MLX. The cue sounds at once
  and the words start about 0.2–0.5 s after a reply arrives. No API key, no extra cost.
- **Polite.** It goes quiet while you're on a call or dictating, and after a call it tells you what came in.

## Why Cowbell

| Instead of… | The trouble | With Cowbell |
|---|---|---|
| Tabbing through terminals | You check the busy ones and miss the one that's waiting | The waiting one calls you |
| macOS notifications | A banner says *something* finished, not what it said | You hear the answer |
| [herdr](https://herdr.dev)'s pane status | It shows the blocked pane, if you're looking at herdr | It tells you out loud, wherever you are. They work best together. |
| `say` in a hook | A robotic voice reads code blocks and paths | A natural voice, code and links left out, long replies summarized |

## Install

Needs an Apple Silicon Mac on macOS 15 or later, the Xcode command line tools
(`xcode-select --install`) and [Claude Code](https://claude.com/claude-code). Homebrew brings Python 3.11. [herdr](https://herdr.dev) is optional and adds
session names and jump-to-pane.

```sh
brew install vedangp57/cowbell/cowbell
cowbell setup
```

`cowbell setup` downloads the voice and dictation models (about 770 MB), builds the menu bar app and
adds the Claude Code hooks. Then reply to any Claude Code session and listen. Running sessions may
need a restart to pick up the hooks.

Want just one part? `cowbell setup --only voice` (hear your sessions, no dictation model) or
`cowbell setup --only dictation` (push-to-talk in any app, no Claude Code hooks).

Update with `brew upgrade cowbell && cowbell setup`. Setup never changes your Cowbell settings.
Check your version with `cowbell --version`, and see what changed in [CHANGELOG.md](CHANGELOG.md).

<details>
<summary><b>Without Homebrew</b></summary>

```sh
git clone https://github.com/VedangP57/cowbell.git && cd cowbell && ./install.sh
```

`./install.sh` takes the same `--only voice` / `--only dictation` options. Run it again after `git pull`.
Coming from **claude-voice**? Run it from here: it moves your settings, models and history over.
</details>

## Good to know

- **Apple Silicon only.** MLX needs it. No Intel, Linux or Windows yet.
- **Claude Code only, for now.** Codex, Cursor and other agents aren't heard yet.
- **What leaves your Mac:** speech and transcription never do. Two optional steps use your Claude
  Code plan, so their text goes to Anthropic like any Claude Code prompt: summaries of long replies
  and dictation cleanup. Turn them off with `"summary": "first_part"` and `"dictation_cleanup": "none"`.
- **What stays on your Mac:** your last 100 dictations are kept in
  `~/.local/state/cowbell/dictations.json` for the Dictation tab. Delete that file to clear them.

---

## What you hear

- **Each finished reply**, starting with the project and session: "acme api, auth refactor. …"
- **Long replies** (600+ characters): a 2–3 sentence spoken summary written by Claude Code (Haiku,
  about 3–6 s), then "There's more." Press ⌃⌥R for the whole reply. If the summary fails, the first part is read.
- **"Needs your approval" / "has a question"** when a session is waiting on you. Claude Code sends
  these after about 6 s without typing.
- **Errors:** "billing service stopped with an error: rate limit."
- **Background agents** that finish after a session went quiet: one line.
- **Sound cues** before the words: the cowbell (two quick strikes) = needs you, tick = done, low tone = failed.

Replies from different sessions wait their turn, and a session's newer reply replaces its own
waiting one. Typing in a session silences that session only. Each project can have its own voice.

## Talk back

- **Hold ⌃⌥ and speak.** When you let go, the text is typed where you are: into the herdr pane
  you're looking at (in kitty, without pressing Enter), or pasted at your cursor in any other app.
  Pasting needs Accessibility permission once; until then the text is copied and you press ⌘V.
- **Hold ⌃⌥⇧ and speak** to reply straight to the session that last spoke. It's submitted, and you
  hear "Sent to …".
- **The pill** at the bottom of the screen shows your voice while you talk, then a spinner, then a tick.
- Speech pauses while you talk. Pressing any other key while holding ⌃⌥ cancels.
- Whisper large-v3-turbo transcribes on your Mac in about 1 s. Claude Code (Haiku) then tidies it in
  about 2 s: it removes filler words, applies "no wait, I mean…", and fixes misheard project names from
  `dictation_vocabulary` and your project list.

## Hotkeys

| ⌃⌥ + | Action |
|---|---|
| S | Skip what's being read |
| X | Stop and clear the queue |
| R | Read the full reply after a summary |
| L | Replay the last reply |
| J | Jump to the session that spoke (focuses its herdr pane) |
| C | Catch me up: the latest unheard reply from each session |
| F | Focus mode: only things that need you; replies wait |
| M | Mute or unmute the project that just spoke (alerts still come through) |
| = / - | Faster / slower |

From a terminal: `cowbell skip|stop|more|replay|jump|catchup|focus|mute|faster|slower|status`.

<details>
<summary><b>The menu bar icon and panel</b></summary>

The icon is the Cowbell mark: a pill with four voice bars, the same shape as the dictation pill.
The bars move while it speaks, follow your voice while you dictate, pulse while it's working, turn
to dots in focus mode and to a pause sign on a call. A number next to it counts what's waiting.

**Click it** for the panel, with two tabs:

- **Voice**
  - **Now playing:** the text with the current sentence highlighted, plus skip, stop, full reply,
    replay and jump.
  - **Up next:** the queue. Hover over an item to play it now or drop it.
  - **Sessions:** every session from the last 12 hours, marked new, needs you, working, error or heard.
  - **Recent:** the last 15 things it said, with search.
- **Dictation**
  - Everything you've said, newest first, and where it went.
  - Click one to see what Whisper heard before cleanup, and copy either version.

**Right-click it** for a menu with every action.
</details>

## Settings

`~/.local/share/cowbell/config.json`, picked up on the next message with no restart.

<details>
<summary><b>All settings</b></summary>

- `project_voices`: project folder name → voice. Other projects get one from `voice_pool`.
  - US female voices: af_heart, af_bella, af_nicole, af_sarah, af_kore, af_aoede, af_nova, af_sky.
  - British female voices: bf_emma, bf_isabella, bf_alice, bf_lily.
  - Male voices: am_\*, bm_\*.
- `summary`: `"claude"` (Claude Code summary) or `"first_part"` (no AI). Also `summary_min_chars` and `summary_model`.
- `short_version`: `false` reads every reply in full.
- Dictation: `dictation`, `dictation_cleanup` (`"claude"` or `"none"`), `dictation_vocabulary`, `terminal_bundle_id`.
- Also: `voice`, `speed`, `sound_cues`, `say_session_name`, `quiet_during_calls`, `announce_needs_you`,
  `announce_subagents`, `focus_mode`, `muted_projects`, `terminal_app`.
</details>

## How it works

<details>
<summary><b>The pieces</b></summary>

| Piece | Role |
|---|---|
| `speak.sh` | Claude Code hook for Stop, StopFailure, Notification, PreToolUse (AskUserQuestion) and SubagentStop. Adds the project (the git repo name, so worktrees say the repo) and the herdr pane and title, then sends JSON to the service's Unix socket. Falls back to macOS `say` if the service is down. |
| `cowbell` | Sends commands to the service. Also the UserPromptSubmit hook. |
| `daemon.py` | Keeps Kokoro loaded and speaks sentence by sentence so audio starts fast. Holds the queue and the focus, mute and catch-up state. Asks Claude Code for summaries (`claude -p` with hooks, tools and MCP off). Transcribes dictation. |
| `hotkeys.swift` → `Cowbell.app` | Menu bar app with global hotkeys (no permissions needed). Detects calls by asking Core Audio whether any app is recording. Records push-to-talk and shows the pill. |

`install.sh` creates a venv in `~/.local/share/cowbell` and downloads the models. It links the code
there from this repo, so edits go live after a restart. It builds and signs the helper app with a local
certificate, so macOS keeps the microphone permission across rebuilds. It starts two launchd agents and
adds the hooks to `~/.claude/settings.json`, after backing that file up.

After editing code: `launchctl kickstart -k gui/$UID/local.cowbell`. After editing `hotkeys.swift`:
run `./install.sh` to rebuild.
</details>

<details>
<summary><b>If a session is silent</b></summary>

1. Its pane may have `CLAUDE_CONFIG_DIR` set, so it never reads the hooks in `~/.claude`. Run
   `unset CLAUDE_CONFIG_DIR && claude`.
2. Check `~/.local/state/cowbell/daemon.log`, which records every queued and spoken item.
3. Restart: `launchctl kickstart -k gui/$UID/local.cowbell` and `…-helper`.
</details>

<details>
<summary><b>If holding ⌃⌥ does nothing</b></summary>

Cowbell needs **Input Monitoring** to see the keys you hold. Without it, macOS hides them and nothing
happens: no pill, no error. The panel then shows "Allow Input Monitoring to hold ⌃⌥".

Open System Settings → Privacy & Security → Input Monitoring, remove Cowbell with **−**, add
`~/.local/share/cowbell/Cowbell.app` with **+**, and turn it on. macOS can drop this permission when
the app is rebuilt, so check here first after `cowbell setup`.
</details>

<details>
<summary><b>Uninstall</b></summary>

```sh
launchctl bootout gui/$UID/local.cowbell; launchctl bootout gui/$UID/local.cowbell-helper
rm ~/Library/LaunchAgents/local.cowbell*.plist ~/.local/bin/cowbell
security delete-keychain ~/.local/share/cowbell/signing.keychain-db   # the local signing certificate
rm -rf ~/.local/share/cowbell ~/.local/state/cowbell
```

Then remove the `cowbell` hooks from `~/.claude/settings.json`. The installer leaves
`settings.json.backup-*` files in `~/.local/share/cowbell`, so copy one out before deleting that folder.
</details>

## License and credits

MIT licensed and free. The models are downloaded at install time and keep their own
licenses: [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) (Apache 2.0) and
[Whisper](https://github.com/openai/whisper) (MIT), run with [MLX](https://github.com/ml-explore/mlx).
Bug reports and pull requests are welcome in [Issues](https://github.com/VedangP57/cowbell/issues).

Cowbell is an independent project. It isn't affiliated with or endorsed by Anthropic. Claude and
Claude Code are trademarks of Anthropic.
