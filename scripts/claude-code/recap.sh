#!/bin/bash
# Claude Code Stop hook for Murmur.
#
# Pipes the final assistant message to Murmur's Read Aloud overlay and then
# auto-starts STT recording so the user can reply by voice. Right Option
# (single tap) or Cmd+Opt+C stops the follow-up recording; the transcription
# pastes back into the terminal where Claude Code ran.
#
# Install it from Murmur: Settings → Claude Code → Hooks → Install. That copies
# this script to ~/.claude/hooks/murmur-recap.sh and adds the Stop hook to
# ~/.claude/settings.json.
#
# Silently exits if Murmur's local HTTP server is unreachable — we deliberately
# don't fall back to macOS `say`, since it would play over the top of any
# currently-queued recap playing in another terminal.

INPUT=$(cat)

# Claude Code fires the Stop hook every time the main loop comes to rest — which
# includes the moment right after launching an async subagent (while it's still
# running) and again when it reports back. Without this guard the recap plays
# once per subagent round-trip. The Stop payload's `background_tasks` lists any
# in-flight work; if anything is still "running", the session isn't truly done,
# so skip and let the next Stop (with an empty list) play the final message.
if printf '%s' "$INPUT" | jq -e '[.background_tasks[]? | select(.status == "running")] | length > 0' >/dev/null 2>&1; then
    exit 0
fi

MSG=$(printf '%s' "$INPUT" | jq -r '.last_assistant_message // empty')

[ -z "$MSG" ] && exit 0

# Walk up the process tree so Murmur can bind the recap to the terminal
# that actually ran Claude Code — not whatever the user switched to while
# Claude was thinking.
pid=$$
ancestors=""
while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
    ancestors="${ancestors}${ancestors:+,}${pid}"
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
    [ -z "$pid" ] && break
done

# Inside tmux, name the session: over ssh the process IDs mean nothing to Murmur,
# but it can find the Rex pane rsess labelled "SESSION@HOST".
TMUX_SESSION=""
[ -n "${TMUX:-}" ] && TMUX_SESSION=$(tmux display-message -p -t "${TMUX_PANE:-}" '#S' 2>/dev/null)
PAYLOAD=$(jq -n --arg text "$MSG" --arg pids "$ancestors" --arg tmux "$TMUX_SESSION" \
    '{text: $text, autoRecordAfter: true, sourcePids: $pids, tmuxSession: $tmux}')

# Murmur acknowledges as soon as it has received the text (202); TTS
# preprocessing and playback happen asynchronously on its side, so the
# hook doesn't block Claude Code while the recap is being generated.
curl -sS -f --connect-timeout 2 -m 10 \
    -X POST http://127.0.0.1:7878/api/v1/read-aloud \
    -H "Content-Type: application/json" \
    -d "$PAYLOAD" >/dev/null 2>&1 || true

exit 0
