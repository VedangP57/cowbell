#!/bin/zsh
# Claude Code hook for cowbell.  Usage: speak.sh [stop|notify|question|subagent]
#   stop      Stop hook: read the finished reply
#   notify    Notification hook: "<project> needs your approval / input"
#   question  PreToolUse on AskUserQuestion: "<project> has a question. ..."
#   subagent  SubagentStop hook: "<project>: <agent> agent finished"
#   error     StopFailure hook: "<project> stopped with an error: rate limit"
# Falls back to macOS `say` for replies if the service isn't running.
SOCK=~/.local/state/cowbell/voice.sock
[[ -n $COWBELL_INTERNAL ]] && exit 0   # the summarizer's own Claude session
event=${1:-stop}
input=$(cat)
j() { print -r -- "$input" | /usr/bin/jq -r "$1"; }

cwd=$(j '.cwd // empty')
# Project = the repo's main folder name, so worktrees still say e.g. "acme_api".
project=""
if common=$(/usr/bin/git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
  project=${${common%/.git}:t}
fi
[[ -z $project ]] && project=${cwd:t}

case $event in
  stop)     kind=reply;    text=$(j '.last_assistant_message // empty') ;;
  question) kind=question; text=$(j '.tool_input.questions[0].question // empty') ;;
  subagent) kind=subagent; text=$(j '.agent_type // empty') ;;
  error)    kind=error;    text=$(j '.error // "unknown" | gsub("_"; " ")') ;;
  notify)
    kind=alert
    case $(j '.notification_type // empty') in
      permission_prompt) text="needs your approval." ;;
      elicitation_dialog|elicitation_url_dialog|agent_needs_input) text="needs your input." ;;
      *) exit 0 ;;
    esac ;;
  *) exit 0 ;;
esac
[[ -z $text ]] && exit 0

# herdr pane and chat title, so the voice can say which session and jump to it.
pane=${HERDR_PANE_ID:-}
title=""
if [[ -n $pane && -x /opt/homebrew/bin/herdr ]]; then
  title=$(/opt/homebrew/bin/herdr agent get "$pane" 2>/dev/null | /usr/bin/jq -r '.result.agent.terminal_title_stripped // empty' 2>/dev/null)
fi

msg=$(/usr/bin/jq -nc --arg k "$kind" --arg s "$(j '.session_id // empty')" --arg p "$project" --arg t "$text" \
  --arg pane "$pane" --arg title "$title" \
  '{type:"speak", kind:$k, session:$s, project:$p, text:$t, pane:$pane, title:$title}')
# The service may be restarting (it takes a few seconds to load the model). Keep trying for
# 20 s before falling back to `say`; falling back early means two voices at once.
for i in {1..40}; do
  if [[ -S $SOCK ]] && print -rn -- "$msg" | /usr/bin/nc -U $SOCK 2>/dev/null; then
    exit 0
  fi
  sleep 0.5
done

# Service down: only replies and alerts fall back to `say`.
print -r -- "$(date +%H:%M:%S) service unreachable for 20 s: fallback 'say' used for [$kind|$project]" \
  >> ~/.local/state/cowbell/fallback.log
[[ $kind == subagent ]] && exit 0
clean=$(print -r -- "$text" | /usr/bin/perl -0pe '
  s/```.*?```/ Code omitted. /gs; s/`([^`]*)`/$1/g;
  s/!?\[([^\]]*)\]\([^)]*\)/$1/g; s{https?://\S+}{link}g;
  s/^\s*(#+|[-*+]|\d+\.|>)\s+//mg; s/[*_~#|]+//g;')
/usr/bin/pkill -x say
nohup /usr/bin/say -r 200 -- "${project//[_-]/ }. ${clean:0:4000}" >/dev/null 2>&1 &!
