#!/bin/bash
# Throwaway probe — reproduces the four verification steps the app's behavior is built
# on. Run it yourself to confirm nothing has drifted on your machine.
#
#   ./probe.sh                 # steps 1–3 (safe, read-only)
#   ./probe.sh <SESSION_ID>    # also step 4: a real headless resume of that session
#
# Step 4 sends a tiny prompt to a REAL session. It costs ~no work, but it DOES append a
# user turn — pass a throwaway/test session id if that matters to you.
set -uo pipefail

echo "================ 1. claude CLI + flags ================"
which claude || echo "claude not found on PATH"
claude --version 2>&1 || true
echo "--- relevant flags present? ---"
claude --help 2>&1 | grep -E -- '-p, --print|--resume|--continue|--output-format|--dangerously-skip-permissions|--session-id|--fork-session' || true

echo ""
echo "================ 2. on-disk layout ================"
echo "projects dirs:"; ls -1 "$HOME/.claude/projects" 2>/dev/null | head
echo "transcripts are <session-id>.jsonl directly in each project dir:"
find "$HOME/.claude/projects" -name '*.jsonl' 2>/dev/null | head -3
echo "sessions-index.json present?"; find "$HOME/.claude" -name 'sessions-index.json' 2>/dev/null | head || echo "  (none)"
echo "sessions/ subfolders under projects?"; find "$HOME/.claude/projects" -maxdepth 2 -type d -name sessions 2>/dev/null | head || echo "  (none)"

echo ""
echo "================ 3. transcript record shape ================"
f=$(find "$HOME/.claude/projects" -name '*.jsonl' 2>/dev/null | head -1)
if [[ -n "${f:-}" ]]; then
  echo "sample: $f"
  python3 - "$f" <<'PY'
import json,sys
cwd=role=text=None
for line in open(sys.argv[1]):
    line=line.strip()
    if not line: continue
    try: o=json.loads(line)
    except: continue
    if cwd is None and o.get('cwd'): cwd=o['cwd']
    if o.get('type')=='assistant' and text is None:
        for b in (o.get('message',{}).get('content') or []):
            if isinstance(b,dict) and b.get('type')=='text': text=b['text'][:80]; role='assistant'; break
    if cwd and text: break
print("top-level cwd:", cwd)
print("assistant text lives in message.content[].text, e.g.:", repr(text))
PY
fi

echo ""
echo "================ 4. headless resume / limit shape ================"
SID="${1:-}"
if [[ -z "$SID" ]]; then
  echo "(skipped — pass a session id to run a real resume)"
  exit 0
fi
# find the cwd for this session so we run from the right project dir
tfile=$(find "$HOME/.claude/projects" -name "$SID.jsonl" 2>/dev/null | head -1)
cwd=$(python3 - "$tfile" <<'PY'
import json,sys
for line in open(sys.argv[1]):
    try: o=json.loads(line)
    except: continue
    if o.get('cwd'): print(o['cwd']); break
PY
)
echo "session cwd: $cwd"
cd "$cwd" || exit 1
echo "--- running: claude -p --resume $SID --output-format json 'say hi' </dev/null ---"
out=$(claude -p --resume "$SID" --output-format json "Reply with exactly: probe ok" </dev/null 2>/tmp/probe_err.txt)
echo "exit code: $?"
echo "stderr:"; cat /tmp/probe_err.txt
echo "stdout (key fields):"
echo "$out" | python3 -c 'import json,sys
o=json.load(sys.stdin)
for k in ("type","subtype","is_error","api_error_status","result","session_id"):
    print(f"  {k}: {o.get(k)!r}")' 2>/dev/null || echo "$out"
