#!/bin/zsh
# Install or update cowbell. Safe to re-run.
#   ./install.sh                    everything: replies read aloud + push-to-talk dictation
#   ./install.sh --only voice       just the voice (no Whisper model, no dictation)
#   ./install.sh --only dictation   just dictation (no voice model, no Claude Code hooks)
# Both come with the menu bar app and the Control+Option keys. Run ./install.sh again to add the rest.
#   - venv + packages + Kokoro model in ~/.local/share/cowbell
#   - code files there are symlinks to this repo, so edits here are live after a restart
#   - two launchd agents: the voice service and the hotkey / menu bar helper
#   - Claude Code hooks merged into ~/.claude/settings.json (backed up first, added only once)
set -euo pipefail

REPO=${COWBELL_SOURCE:-${0:A:h}}   # Homebrew sets this to its stable opt folder
S=~/.local/share/cowbell
STATE=~/.local/state/cowbell
LA=~/Library/LaunchAgents
SETTINGS=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json

say_step() { print -P "%F{cyan}==>%f $1"; }

VOICE=true DICTATION=true
again=${COWBELL_SOURCE:+cowbell setup}; again=${again:-./install.sh}   # what to tell the user to run
case "${1:-}${2:+ $2}" in
  "") ;;
  "--only voice"|--voice-only) DICTATION=false ;;
  "--only dictation"|--dictation-only) VOICE=false ;;
  *) print "usage: $again [--only voice | --only dictation]"; exit 2 ;;
esac

[[ $(uname -m) == arm64 ]] || { print "cowbell needs an Apple Silicon Mac (MLX)."; exit 1; }
PY=$(command -v python3.11 || true)
[[ -n $PY ]] || { print "Python 3.11 is required (brew install python@3.11)."; exit 1; }
for t in /usr/bin/jq /usr/bin/nc swiftc; do command -v $t >/dev/null || { print "missing: $t"; exit 1; }; done

# Earlier versions were called claude-voice: move that install over once (models, venv, settings, history).
OLD=~/.local/share/claude-voice
if [[ -d $OLD && ! -e $S ]]; then
  say_step "Moving your claude-voice install to cowbell"
  for n in local.claude-voice local.claude-voice-hotkeys; do
    launchctl bootout gui/$UID/$n 2>/dev/null || true
    rm -f $LA/$n.plist
  done
  for i in {1..50}; do pgrep -f "claude-voice/daemon.py|ClaudeVoice.app" >/dev/null || break; sleep 0.1; done
  mv $OLD $S
  [[ -d ~/.local/state/claude-voice && ! -e $STATE ]] && mv ~/.local/state/claude-voice $STATE
  rm -f $S/voicectl ~/.local/bin/voicectl $S/claude-voice-hotkeys
  [[ -d $S/ClaudeVoice.app ]] && rm -r $S/ClaudeVoice.app
  if [[ -f $S/signing.keychain-db ]]; then           # new app name, new certificate
    security delete-keychain $S/signing.keychain-db 2>/dev/null || rm -f $S/signing.keychain-db
    rm -f $S/signing.pw
  fi
  tccutil reset Microphone local.claude-voice.helper >/dev/null 2>&1 || true
  tccutil reset Accessibility local.claude-voice.helper >/dev/null 2>&1 || true
fi

mkdir -p $S $STATE $S/summarizer-cwd ~/.local/bin

say_step "Python environment"
[[ -x $S/venv/bin/python ]] || $PY -m venv $S/venv
$S/venv/bin/python -m pip install -q --disable-pip-version-check -r $REPO/requirements.lock

if $VOICE; then
  say_step "Kokoro voice model (about 330 MB, first run only)"
  HF_HOME=$S/hf $S/venv/bin/python -I -c \
    "from huggingface_hub import snapshot_download; snapshot_download('mlx-community/Kokoro-82M-bf16')" >/dev/null
fi

say_step "Linking code from $REPO"
for f in daemon.py speak.sh cowbell hotkeys.swift; do ln -sfn $REPO/$f $S/$f; done
chmod +x $REPO/speak.sh $REPO/cowbell
ln -sfn $S/cowbell ~/.local/bin/cowbell
[[ -f $S/config.json ]] || cp $REPO/config.example.json $S/config.json
# Record which parts are installed (read by the service and the menu bar app). Your own settings in
# config.json, such as "dictation": false, are left alone.
print -r -- "$($VOICE && print -n 'voice ')$($DICTATION && print -n 'dictation')" > $S/installed

if $DICTATION; then
  say_step "Whisper dictation model (about 440 MB, first run only)"
  HF_HOME=$S/hf $S/venv/bin/python -I -c "from huggingface_hub import snapshot_download as d; \
  d('mlx-community/whisper-large-v3-turbo-q4'); d('openai/whisper-large-v3-turbo', allow_patterns=['*.json','*.txt'])" >/dev/null
fi

say_step "Building the Cowbell helper app (menu bar, hotkeys, dictation)"
APP=$S/Cowbell.app
mkdir -p $APP/Contents/MacOS
cp $REPO/Cowbell-Info.plist $APP/Contents/Info.plist
swiftc -swift-version 5 -O $REPO/hotkeys.swift -o $APP/Contents/MacOS/cowbell-helper.new \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $REPO/Cowbell-Info.plist
mv $APP/Contents/MacOS/cowbell-helper.new $APP/Contents/MacOS/cowbell-helper
# app icon (shown in permission dialogs and Finder), rendered by the helper itself
ICONSET=$(mktemp -d)/AppIcon.iconset; mkdir -p $ICONSET $APP/Contents/Resources
$APP/Contents/MacOS/cowbell-helper --render-icon $ICONSET/icon_512x512@2x.png
for sz in 16 32 128 256 512; do
  sips -z $sz $sz $ICONSET/icon_512x512@2x.png --out $ICONSET/icon_${sz}x${sz}.png >/dev/null
  sips -z $((sz*2)) $((sz*2)) $ICONSET/icon_512x512@2x.png --out $ICONSET/icon_${sz}x${sz}@2x.png >/dev/null
done
iconutil -c icns $ICONSET -o $APP/Contents/Resources/AppIcon.icns
# Sign with a fixed local certificate (made once, kept in its own keychain) so macOS keeps the
# microphone and Accessibility permissions across rebuilds. An ad-hoc signature changes every build.
KC=$S/signing.keychain-db
CN="Cowbell Local Signing"
if [[ ! -f $KC ]]; then
  say_step "Creating a local code-signing certificate (first run only)"
  pw=$(openssl rand -hex 16); (umask 077; print -r -- $pw > $S/signing.pw)
  security create-keychain -p $pw $KC
  security set-keychain-settings $KC          # no auto-lock
  tmpd=$(mktemp -d)
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$CN" \
    -addext "extendedKeyUsage=critical,codeSigning" -addext "keyUsage=critical,digitalSignature" \
    -addext "basicConstraints=critical,CA:false" -keyout $tmpd/k.pem -out $tmpd/c.pem 2>/dev/null
  openssl pkcs12 -export -legacy -inkey $tmpd/k.pem -in $tmpd/c.pem -out $tmpd/id.p12 -passout pass:x 2>/dev/null \
    || openssl pkcs12 -export -inkey $tmpd/k.pem -in $tmpd/c.pem -out $tmpd/id.p12 -passout pass:x
  security import $tmpd/id.p12 -k $KC -P x -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k $pw $KC >/dev/null
  rm -f $tmpd/k.pem $tmpd/c.pem $tmpd/id.p12; rmdir $tmpd
fi
security unlock-keychain -p "$(cat $S/signing.pw)" $KC
SIGN_ID=$(security find-certificate -c "$CN" -Z $KC | awk '/SHA-1/{print $NF}')
codesign --force --sign $SIGN_ID --keychain $KC --identifier local.cowbell.helper $APP
rm -f $S/cowbell-helper   # the old bare binary, from before the app bundle

say_step "Starting the background services"
for n in local.cowbell local.cowbell-helper; do
  sed "s|__HOME__|$HOME|g" $REPO/launchd/$n.plist.template > $LA/$n.plist
  launchctl bootout gui/$UID/$n 2>/dev/null || true
  for i in {1..50}; do launchctl print gui/$UID/$n >/dev/null 2>&1 || break; sleep 0.1; done  # bootout is async
  launchctl bootstrap gui/$UID $LA/$n.plist
done

say_step "Claude Code hooks in $SETTINGS"
[[ -f $SETTINGS ]] || print '{}' > $SETTINGS
cp $SETTINGS $S/settings.json.backup-$(date +%Y%m%d-%H%M%S)
SP=$S/speak.sh
VC=$S/cowbell
tmp=$(mktemp)
/usr/bin/jq --arg sp "$SP" --arg vc "$VC" --argjson voice $VOICE '
  def add($ev; $matcher; $cmd; $async):
    if ([.hooks[$ev][]?.hooks[]?.command] | index($cmd)) then .
    else .hooks[$ev] = ((.hooks[$ev] // []) + [
      ({hooks: [({type: "command", command: $cmd} + (if $async then {async: true} else {timeout: 5} end))]}
       + (if $matcher then {matcher: $matcher} else {} end))])
    end;
  .hooks = (.hooks // {})
  # drop hooks left by the old claude-voice install (and our own when the voice is not installed)
  | .hooks |= with_entries(.value |= [.[] | .hooks |= [.[] | select((.command // "") as $c
                                                         | ($c | contains("/.local/share/claude-voice/"))
                                                           or ((($voice) | not) and ($c | startswith($sp) or startswith($vc)))
                                                         | not)]
                                           | select((.hooks | length) > 0)])
  | if $voice | not then . else .
  | add("Stop"; null; $sp; true)
  | add("StopFailure"; null; "\($sp) error"; true)
  | add("Notification"; "permission_prompt|elicitation_dialog|elicitation_url_dialog|agent_needs_input"; "\($sp) notify"; true)
  | add("PreToolUse"; "^AskUserQuestion$"; "\($sp) question"; true)
  | add("SubagentStop"; ".+"; "\($sp) subagent"; true)
  | add("UserPromptSubmit"; null; "\($vc) prompt-hook"; false)
  end
' $SETTINGS > $tmp
/usr/bin/jq -e . $tmp >/dev/null && cp $tmp $SETTINGS
rm -f $tmp

say_step "Done"
if ! $VOICE; then print "Installed: dictation (hold Control+Option and talk). Add the voice with $again"
elif ! $DICTATION; then print "Installed: the voice. Add dictation with $again"
else print "Installed: the voice and dictation."; fi
print "Log:      $STATE/daemon.log"
print "Settings: $S/config.json"
print "Restart running Claude Code sessions if they stay silent."
