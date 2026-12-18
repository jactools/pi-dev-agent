#!/usr/bin/env bash
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
rad_log t04-pi-smoke
rad_endpoint
: "${RAD_MODEL_ID:?Set RAD_MODEL_ID to the exact endpoint model ID}"
export RADIANCE_BASE_URL RAD_MODEL_ID RADIANCE_API_KEY="${RADIANCE_API_KEY:-local-unused}"
mkdir "$RAD_RUN/pi" "$RAD_RUN/work"
python3 - "$RAD_RUN/pi/models.json" <<'PY'
import json, os, sys
with open(sys.argv[1], 'w') as out:
    json.dump({'providers': {'radiance-pilot': {
        'baseUrl': os.environ['RADIANCE_BASE_URL'], 'api': 'openai-completions',
        'apiKey': '$RADIANCE_API_KEY', 'models': [{'id': os.environ['RAD_MODEL_ID'],
        'contextWindow': 32768, 'maxTokens': 512}]
    }}}, out)
PY
cd "$RAD_RUN/work"
printf '%s\n' 'pilot-lookup-7a491e' > fixture.txt
# Keep TUI config/defaults, project files, and real credentials out of the smoke run.
# --print is required for non-interactive mode (process prompt and exit); without
# it Pi opens the TUI and ignores the positional prompt. --mode json emits the
# event stream the checker below parses.
pi --agent-dir "$RAD_RUN/pi" --provider radiance-pilot --model "$RAD_MODEL_ID" \
  --no-session --no-extensions --no-skills --tools read --mode json --print \
  'Use the read tool on fixture.txt, then return its exact contents.' > "$RAD_RUN/$(basename "$RAD_RUN")-events.jsonl"
python3 - "$RAD_RUN/$(basename "$RAD_RUN")-events.jsonl" <<'PY'
import json, sys
# Pi --mode json emits an event stream. The final assistant text is NOT in an
# assistant message_end (those carry system/user/toolResult roles); it lives in
# the turn_end.message.content text parts and in streamed message_update
# text_end events. Accept any of those so a working round trip is not failed on
# a schema detail.
NEEDLE = 'pilot-lookup-7a491e'
seen_start = seen_result = streamed_answer = False


def has_needle(content):
    return any(isinstance(part, dict) and NEEDLE in part.get('text', '')
               for part in content or [] if isinstance(part, dict))


with open(sys.argv[1]) as file:
    for row in file:
        try:
            event = json.loads(row)
        except json.JSONDecodeError:
            continue
        etype = event.get('type')
        if etype == 'tool_execution_start' and event.get('toolName') == 'read':
            seen_start = True
        elif seen_start and etype == 'tool_execution_end' and not event.get('isError'):
            seen_result = True
        # Final assistant text after the tool result: turn_end is authoritative.
        if seen_result and etype == 'turn_end':
            message = event.get('message', {})
            if message.get('role') == 'assistant' and has_needle(message.get('content')):
                streamed_answer = True
        # Streamed text deltas also carry the answer (text_end content).
        if seen_result and etype == 'message_update':
            aev = event.get('assistantMessageEvent', {})
            if aev.get('type') == 'text_end' and NEEDLE in aev.get('content', ''):
                streamed_answer = True
if not (seen_start and seen_result and streamed_answer):
    sys.exit(f'Pi read-tool round trip did not complete (start={seen_start}, result={seen_result}, answer={streamed_answer})')
print('Pi read-tool round trip passed')
PY
