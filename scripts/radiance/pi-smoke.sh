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
pi --agent-dir "$RAD_RUN/pi" --provider radiance-pilot --model "$RAD_MODEL_ID" \
  --no-session --no-extensions --no-skills --tools read --mode json \
  'Use the read tool on fixture.txt, then return its exact contents.' > "$RAD_RUN/$(basename "$RAD_RUN")-events.jsonl"
python3 - "$RAD_RUN/$(basename "$RAD_RUN")-events.jsonl" <<'PY'
import json, sys
seen_start = seen_result = streamed_answer = False
with open(sys.argv[1]) as file:
    for row in file:
        event = json.loads(row)
        if event.get('type') == 'tool_execution_start' and event.get('toolName') == 'read':
            seen_start = True
        if seen_start and event.get('type') == 'tool_execution_end' and not event.get('isError'):
            seen_result = True
        if seen_result and event.get('type') == 'message_end':
            message = event.get('message', {})
            if message.get('role') == 'assistant' and any('pilot-lookup-7a491e' in part.get('text', '') for part in message.get('content', [])):
                streamed_answer = True
if not (seen_start and seen_result and streamed_answer):
    sys.exit('Pi read-tool round trip did not complete')
print('Pi read-tool round trip passed')
PY
