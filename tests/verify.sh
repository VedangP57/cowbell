#!/bin/zsh
# Silent checks for cowbell (nothing is spoken). Exit 0 = all passed.
set -u
REPO=${0:A:h:h}
S=~/.local/share/cowbell
PY=$S/venv/bin/python
fail=0
ok()  { print "PASS $1"; }
bad() { print "FAIL $1"; fail=1; }

# 1. Everything parses / compiles.
$PY -I -m py_compile $REPO/daemon.py && ok "daemon.py compiles" || bad "daemon.py compiles"
for f in speak.sh cowbell install.sh tests/verify.sh; do zsh -n $REPO/$f && ok "$f parses" || bad "$f parses"; done
swiftc -swift-version 5 -typecheck $REPO/hotkeys.swift 2>/dev/null && ok "hotkeys.swift typechecks" || bad "hotkeys.swift typechecks"

# 2. Text logic (no audio, no model load).
logic=$(HF_HUB_OFFLINE=1 PYTHONWARNINGS=ignore $PY -I - "$REPO" <<'EOF' 2>&1
import sys; sys.path.insert(0, sys.argv[1]); import daemon as d
def check(name, cond): print(("PASS " if cond else "FAIL ") + name)
t = d.clean("## Done\nFixed `src/a.ts:42`.\n```js\nx=1\n```\nSee https://x.io now.")
check("clean strips code, links, paths", "Code omitted" in t and "link" in t and "a file" in t and "```" not in t and "#" not in t)
short, rest = d.short_version("Intro.\n\n" + "\n\n".join("Paragraph %d. " % i + "Detail here. " * 12 for i in range(8)), 450)
check("long text splits into short + rest", 0 < len(short) <= 700 and len(rest) > 150)
check("short text kept whole", d.short_version("The build passed.", 450) == ("The build passed.", ""))
check("failure detection", d.looks_failed("I couldn't reach the database.") and not d.looks_failed("All tests pass."))
check("session title cleanup", d.spoken_title("Fix login redirect (#42)") == "Fix login redirect")
import os, tempfile
tmp = tempfile.mkdtemp()
d.STATUS = os.path.join(tmp, "status.json")          # never touch the live status file
d.INSTALLED = os.path.join(tmp, "installed")
check("no install record means both parts", d.installed("voice") and d.installed("dictation"))
open(d.INSTALLED, "w").write("dictation\n")
check("dictation-only install turns the voice off", not d.voice_on() and d.installed("dictation") and not d.installed("voice"))
d.pending.clear(); d.handle({"type": "replay"}); d.notice("test")
check("voice off: commands queue nothing", len(d.pending) == 0)
open(d.INSTALLED, "w").write("voice dictation\n")
d.handle({"type": "replay"})
check("voice on: replay queues a notice", len(d.pending) == 1)
d.pending.clear()
check("who() joins project and title", d.who({"project": "acme_api", "title": "auth refactor"}).startswith("acme api, auth refactor"))
b = d.cowbell_cue(); d._cues.clear(); d.load_cues()
check("needs-you cue is the cowbell, not a system sound", 0.3 < len(b) / d.SR < 1.0 and 0 < abs(b).max() <= 0.5 and d._cues["alert"][:len(b)].tolist() == b.tolist())
check("done cue has no long silent tail", "done" not in d._cues or len(d._cues["done"]) / d.SR < 0.3)
# The first sentence is generated while the cue plays, so the words follow the cue without a wait.
import time, types, numpy as np, threading
class Out:
    def write(self, a): time.sleep(len(a) / d.SR)
calls = []
class Model:
    def generate(self, **k):
        calls.append(time.perf_counter()); time.sleep(0.25)
        yield types.SimpleNamespace(audio=np.zeros(240, np.float32))
d.cue_for = lambda item: "test"; d._cues["test"] = np.zeros(int(d.SR * 0.4), np.float32)
d.HISTORY = os.path.join(tmp, "history.json"); d.remember = lambda *a: None
t = time.perf_counter(); d.speak(Model(), Out(), {"kind": "notice", "text": "Hello there."}, threading.Event()); took = time.perf_counter() - t
check("speech is generated while the cue plays", calls and calls[0] - t < 0.15 and took < 0.55)
# Without Accessibility the text is only copied, and the dictation history says so.
d.stt = types.SimpleNamespace(generate=lambda *a, **k: types.SimpleNamespace(text="hello world")); d.stt_ready.set(); d.cleanup = lambda r: r
r1 = d.dictate({"path": "x", "mode": "insert", "front_app": "com.apple.Safari", "can_paste": False})
r2 = d.dictate({"path": "x", "mode": "insert", "front_app": "com.apple.Safari"})
check("dictation without Accessibility is recorded as copied", r1.get("action") == "copy" and r2.get("action") == "paste")
# Restarting PortAudio breaks playback after a few restarts (every write runs dry: crackle), so the
# service keeps one stream while the output device stays the same, and never restarts PortAudio.
import sounddevice as sd
restarts = []; real_term = sd._terminate; sd._terminate = lambda: restarts.append(1) or real_term()
here = sd.query_devices(kind="output")["name"]; d.default_output_name = lambda: here
s1 = d.fresh_output(None); same = all(d.fresh_output(s1) is s1 for _ in range(5)); s1.close()
d.default_output_name = lambda: "A device plugged in after start"; why = []
d.restart_service = lambda w: why.append(w) or (_ for _ in ()).throw(SystemExit)
try: d.fresh_output(None)
except SystemExit: pass
sd._terminate = real_term
check("one output stream per device, PortAudio never restarted", same and not restarts and len(why) == 1)
# A device known by name whose open fails (stale after a replug) restarts the service once, then
# not again within the cooldown, so a device that is really broken can't cause a restart loop.
d.OUTPUT_RESTART_MARK = os.path.join(tmp, "output-restart")
d.default_output_name = lambda: here; d._out_device = None; why = []
real_os = sd.OutputStream
def broken(*a, **k): raise sd.PortAudioError("Error opening OutputStream", -9986)
sd.OutputStream = broken
outcomes = []
for _ in range(2):
    try: d.fresh_output(None); outcomes.append("opened")
    except SystemExit: outcomes.append("restarted")
    except sd.PortAudioError: outcomes.append("raised")
sd.OutputStream = real_os
later = d.output_restart_allowed(now=time.time() + d.OUTPUT_RESTART_COOLDOWN + 1)
check("failed open restarts once, not again within the cooldown", outcomes == ["restarted", "raised"] and len(why) == 1 and later)
EOF
)
print -l -- ${(M)${(f)logic}:#(PASS|FAIL)*}
# fail on any FAIL line, and also if the script crashed before printing all 16 PASS lines
[[ $logic == *FAIL* || ${#${(M)${(f)logic}:#PASS*}} -ne 16 ]] && { fail=1; [[ $logic == *Traceback* ]] && print -r -- "$logic" | tail -5; }

# 2b. The installer records which parts are installed and never edits config.json.
line=$(grep -F '> $S/installed' $REPO/install.sh)
td=$(mktemp -d); for parts in "false true" "true false" "true true"; do
  rec=$(S=$td VOICE=${parts% *} DICTATION=${parts#* } zsh -c "$line && cat \$S/installed"); print -n "$rec|"; done > $td/out
rec=$(<$td/out); rm -r $td
[[ $rec == "dictation|voice |voice dictation|" ]] && ok "install record for --only dictation" || bad "install record for --only dictation: '$rec'"
grep -qE 'config\.json' <(grep -vE '^\s*#|cp \$REPO/config\.example\.json|^print' $REPO/install.sh) \
  && bad "install.sh writes config.json (it must only create it)" || ok "install.sh leaves config.json alone"

# 2c. Version, cowbell setup, and the source folder Homebrew sets.
[[ "$($REPO/cowbell --version 2>/dev/null)" == "cowbell $(<$REPO/VERSION 2>/dev/null)" && -s $REPO/VERSION ]] \
  && ok "cowbell --version" || bad "cowbell --version"
td=$(mktemp -d); print -r -- '#!/bin/zsh
print -r -- "$*"' > $td/install.sh; chmod +x $td/install.sh
[[ "$(COWBELL_SOURCE=$td $REPO/cowbell setup --only voice 2>&1)" == "--only voice" ]] \
  && ok "setup forwards to install.sh" || bad "setup forwards to install.sh"
rm -r $td
grep -qF 'REPO=${COWBELL_SOURCE:-${0:A:h}}' $REPO/install.sh && ok "install.sh honours COWBELL_SOURCE" || bad "install.sh honours COWBELL_SOURCE"

# A Cellar path (versioned, removed on upgrade) maps to Homebrew's stable opt folder.
td=$(mktemp -d); mkdir -p $td/Cellar/cowbell/9.9.9/libexec $td/opt/cowbell; ln -s ../../Cellar/cowbell/9.9.9/libexec $td/opt/cowbell/libexec
cp $REPO/cowbell $td/Cellar/cowbell/9.9.9/libexec/; print 9.9.9 > $td/Cellar/cowbell/9.9.9/libexec/VERSION
print -r -- '#!/bin/zsh
print -r -- "$COWBELL_SOURCE"' > $td/Cellar/cowbell/9.9.9/libexec/install.sh; chmod +x $td/Cellar/cowbell/9.9.9/libexec/install.sh
[[ "$(env -u COWBELL_SOURCE $td/Cellar/cowbell/9.9.9/libexec/cowbell setup)" == "${td:A}/opt/cowbell/libexec" ]] \
  && ok "setup from the Cellar uses the opt folder" || bad "setup from the Cellar uses the opt folder"
rm -r $td
# The release script never publishes the checksum of a failed download.
tf=$(mktemp); print -n "cowbell" > $tf
[[ "$($REPO/scripts/release.sh --sha file://$tf 2>/dev/null)" == "$(shasum -a 256 < $tf | cut -c1-64)" ]] \
  && ! $REPO/scripts/release.sh --sha file:///nonexistent/cowbell.tar.gz >/dev/null 2>&1 \
  && ok "release checksum: real file only" || bad "release checksum: real file only"
rm -f $tf
# The release script refuses when this branch is not built on the remote's main.
tc=$(mktemp -d); git clone -q $REPO $tc/c 2>/dev/null
( cd $tc/c && git remote add public git@github.com:VedangP57/cowbell.git \
  && git update-ref refs/remotes/public/main $(git commit-tree -m other $(git hash-object -t tree /dev/null)) \
  && print "\n## 9.9.9\n- test" >> CHANGELOG.md && git commit -qam test && cp $REPO/scripts/release.sh scripts/ \
  && COWBELL_NO_FETCH=1 scripts/release.sh 9.9.9 --dry-run >/dev/null 2>&1 ) \
  && bad "release refuses a branch not built on main" || ok "release refuses a branch not built on main"
rm -rf $tc
# Setup messages name the command the user actually has.
u_brew=$(COWBELL_SOURCE=/x zsh $REPO/install.sh --bogus 2>&1)
u_clone=$(env -u COWBELL_SOURCE zsh $REPO/install.sh --bogus 2>&1)
if [[ $u_brew == "usage: cowbell setup "* && $u_clone == "usage: ./install.sh "* ]] && ! grep -qF 'with ./install.sh"' $REPO/install.sh; then
  ok "install.sh names cowbell setup under Homebrew"; else bad "install.sh names cowbell setup under Homebrew"; fi
# The release publishes as VedangP57 whatever gh account is active, and refuses before changing
# anything when that login is missing. The fake gh answers only for VedangP57's own token.
fg=$(mktemp -d); print -r -- '#!/bin/zsh
case "$*" in
  "auth token -u VedangP57") [[ -n ${FAKE_OWNER_TOKEN:-} ]] && print -r -- $FAKE_OWNER_TOKEN || exit 1 ;;
  "api repos/VedangP57/cowbell --jq .permissions.push") [[ ${GH_TOKEN:-} == owner-token ]] && print true || print false ;;
esac' > $fg/gh; chmod +x $fg/gh
no_login=$(COWBELL_GH=$fg/gh $REPO/scripts/release.sh 9.9.9 --dry-run 2>&1)
as_owner=$(COWBELL_GH=$fg/gh FAKE_OWNER_TOKEN=owner-token GH_TOKEN=other-account $REPO/scripts/release.sh 9.9.9 --dry-run 2>&1)
rm -r $fg
if [[ $no_login == *"not logged in as VedangP57"* && $as_owner != *VedangP57* && $as_owner == *CHANGELOG* ]]; then
  ok "release publishes as VedangP57, whatever account is active"; else bad "release publishes as VedangP57: '$no_login' / '$as_owner'"; fi
# 2d. The release script refuses before it changes anything.
$REPO/scripts/release.sh 1.2 --dry-run >/dev/null 2>&1 && bad "release refuses a bad version" || { [[ -x $REPO/scripts/release.sh ]] && ok "release refuses a bad version" || bad "release refuses a bad version (no script)"; }
$REPO/scripts/release.sh 9.9.9 --dry-run >/dev/null 2>&1 && bad "release refuses a missing changelog entry" || { [[ -x $REPO/scripts/release.sh ]] && ok "release refuses a missing changelog entry" || bad "release refuses a missing changelog entry (no script)"; }

# 3. Running service: exactly one copy, a second copy refuses, the hook delivers.
if launchctl print gui/$UID/local.cowbell >/dev/null 2>&1; then
  n=$(pgrep -f "cowbell/daemon\.py|[ /]daemon\.py$" | wc -l | tr -d ' ')
  [[ $n == 1 ]] && ok "exactly one voice service running" || bad "exactly one voice service running (found $n)"
  out=$(HF_HOME=$S/hf HF_HUB_OFFLINE=1 PYTHONWARNINGS=ignore $PY -I $S/daemon.py 2>&1)
  [[ $out == *"already running"* ]] && ok "second copy refuses to start" || bad "second copy refuses to start: $out"
  L=~/.local/state/cowbell/daemon.log; n0=$(wc -l < $L)
  cowbell status >/dev/null && ok "status readable" || bad "status readable"
  # call_off outside a call changes nothing and speaks nothing
  if print -rn -- '{"type":"call_off"}' | /usr/bin/nc -U ~/.local/state/cowbell/voice.sock; then
    ok "socket accepts messages"; else bad "socket accepts messages"; fi
  sleep 0.5; tail -n +$((n0+1)) $L | grep -q "bad message" && bad "service parsed message" || ok "service parsed message"
else
  print "SKIP service checks (local.cowbell not loaded)"
fi

exit $fail
