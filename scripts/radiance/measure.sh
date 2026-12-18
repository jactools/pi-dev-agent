#!/usr/bin/env bash
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
rad_log t03-measure
# A wrapper (e.g. measure-baseline.sh) may have resolved endpoint/model into
# handoff files in ITS run dir; rad_log above mktemps a fresh $RAD_RUN, so the
# wrapper points at that dir via RAD_HANDOFF. Those values win over the
# environment so the two can never disagree about which server/model ran.
if [ -n "${RAD_HANDOFF:-}" ] && [ -f "$RAD_HANDOFF/model_id" ]; then
  [ -f "$RAD_HANDOFF/endpoint" ] && RADIANCE_BASE_URL=$(cat "$RAD_HANDOFF/endpoint") && export RADIANCE_BASE_URL
  RAD_MODEL_ID=$(cat "$RAD_HANDOFF/model_id")
  export RAD_MODEL_ID
  printf 'handoff from %s: endpoint=%s model=%s\n' "$RAD_HANDOFF" "$RADIANCE_BASE_URL" "$RAD_MODEL_ID"
fi
rad_endpoint
: "${RAD_MODEL_ID:?Set RAD_MODEL_ID to the exact endpoint model ID}"
export RADIANCE_BASE_URL RAD_MODEL_ID
# Public/synthetic fixture only: bodies are never printed or saved by this script.
python3 - "${1:-smoke}" <<'PY'
import json, os, statistics, sys, time, urllib.request

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None

opener = urllib.request.build_opener(NoRedirect)
base = os.environ['RADIANCE_BASE_URL']
model = os.environ['RAD_MODEL_ID']
headers = {'Content-Type': 'application/json'}
if os.getenv('RADIANCE_API_KEY'):
    headers['Authorization'] = 'Bearer ' + os.environ['RADIANCE_API_KEY']


def request(path, data=None):
    payload = json.dumps(data).encode() if data is not None else None
    return opener.open(urllib.request.Request(base + path, data=payload, headers=headers), timeout=120)


def measure(prompt, limit, stream):
    body = {'model': model, 'messages': [{'role': 'user', 'content': prompt}],
            'max_tokens': limit, 'temperature': 0, 'stream': stream}
    if stream:
        body['stream_options'] = {'include_usage': True}
    start = time.monotonic()
    first = None
    usage = None
    done = False
    with request('/chat/completions', body) as response:
        if not stream:
            message = json.load(response)['choices'][0]['message']
            # Reasoning models may put the answer in reasoning_content, or spend
            # the whole budget on reasoning; any generated text is a valid reply.
            if not (message.get('content') or message.get('reasoning_content')):
                raise ValueError('Empty completion')
            return
        for line in response:
            if not line.startswith(b'data:'):
                continue
            value = line[5:].strip()
            if value == b'[DONE]':
                done = True
                break
            event = json.loads(value)
            usage = event.get('usage') or usage
            # First content OR reasoning delta marks time-to-first-token.
            if first is None and any(
                choice.get('delta', {}).get('content') or choice.get('delta', {}).get('reasoning_content')
                for choice in event.get('choices', [])):
                first = time.monotonic()
    end = time.monotonic()
    if first is None or not done:
        raise ValueError('Missing streamed content or completion marker')
    count = usage.get('completion_tokens') if usage else None
    return {'ttft_s': first-start, 'total_s': end-start,
            'prompt_tokens': usage.get('prompt_tokens') if usage else None,
            'completion_tokens': count,
            # From server usage, not a content-token guess: authoritative for
            # reasoning models whose final answer may be short.
            'approx_decode_tok_s': count/(end-first) if count and count > 1 and end > first else None}


try:
    mode = sys.argv[1]
    if mode not in ('smoke', 'bench'):
        raise ValueError('Expected smoke or bench')
    with request('/models') as response:
        listed = [row['id'] for row in json.load(response)['data']]
        if model not in listed:
            # The message is script-authored; listing IDs are server-authored but
            # are not credentials or response bodies — this is what distinguishes
            # a typo'd RAD_MODEL_ID from a server hiccup.
            raise ValueError(f'Model not listed by server: want {model!r}, listed {listed!r}')
    short = 'Explain three straightforward practices for writing maintainable Python, with examples.'
    if mode == 'smoke':
        measure(short, 64, False)
        print(json.dumps(measure(short, 64, True)))
    else:
        # size = number of fixture lines; ~18 tokens/line, so 1200 ≈ 20.5K and
        # 9000 ≈ 161K prompt tokens (the SSD-tier probe, under the 180K cap with
        # headroom for the 256-token completion). A long-context case is expensive
        # (prefill scales with prompt), so it runs once, not three times.
        cases = [('short', 0, 3), ('long', 1200, 3)]
        if os.getenv('RAD_CTX_PROBE'):
            cases.append(('ctx160k', 9000, 1))
        for label, size, reps in cases:
            rows = []
            for rep in range(reps):
                # Vary the first line to limit reuse of a long cached prefix.
                prompt = f'Fixture run {rep}.\n' + ''.join(
                    f'Entry {i}: check limits, report errors, and store results.\n' for i in range(size)
                ) + short
                rows.append(measure(prompt, 256, True))
                print(json.dumps({'case': label, 'repeat': rep + 1, **rows[-1]}))
            print(json.dumps({'case': label, 'median': {key: statistics.median(row[key] for row in rows)
                  if all(row[key] is not None for row in rows) else None for key in rows[0]}}))
except urllib.error.HTTPError as exc:
    # The server's error body is the only place that says WHY a request was
    # rejected (e.g. context length exceeded). It is a short diagnostic string,
    # not a credential or private prompt, so surface it truncated.
    try:
        detail = exc.read(500).decode('utf-8', 'replace').strip()
    except Exception:
        detail = ''
    print(f'API check failed: HTTPError {exc.code} {exc.reason}: {detail}', file=sys.stderr)
    sys.exit(1)
except Exception as exc:
    # Do not expose server response bodies or local authentication data.
    # The exception message is script-authored (never server-controlled), so it
    # is safe to print — it is what distinguishes e.g. 'Model not listed' from
    # 'Empty completion'.
    print(f'API check failed: {type(exc).__name__}: {exc}, HTTP status={getattr(exc, "code", "n/a")}', file=sys.stderr)
    sys.exit(1)
PY
