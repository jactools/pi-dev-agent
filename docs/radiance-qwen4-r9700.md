# Implementation plan: Radiance + Qwen4 on one R9700

**Status:** T01 preflight completed; T02 artifact preparation pending.  
**Canonical plan:** `20261216-01-radiance-qwen4-on-r9700` in the `pi-dev-agent` document-store collection, topic `92746949eb4b485e9776ef870fc7b662`.

## Goal and scope

Run Qwen4‑35B‑A3B on Ubuntu 24.04.4 with one Radeon AI PRO R9700 (32 GB) and the existing SATA SSD. Measure whether Radiance beats the current llama.cpp setup for coding, then make it an optional Pi provider if it passes. Keep llama.cpp and the current Pi default unchanged. No new hardware, public endpoint, Pi extension, or automatic fallback to a hosted provider is part of this pilot.

## Progress
- **T01 — Preflight completed.** R9700 (`gfx1201`), SATA storage, and sufficient disk space are available. The script still returned failure because Docker access was denied, so it must be rerun with the correct Docker group before proceeding. Evidence: `logs/radiance/20261216T215717Z-t01-preflight.vqXKcU/`.
- [ ] **T02 — Container workflow scripted; pull, download and serve pending.** `install-container.sh`, `download-model.sh` and `serve-container.sh` are added alongside the native `artifacts.sh`/`serve.sh`. They require the pinned image reference, reviewed model commit/checksum and `MODEL_DIR`; nothing was pulled or served yet. Docker access on the GPU host must be sorted first.
- **T03 — Scripts ready; measurements pending.** `scripts/radiance/measure.sh` covers model discovery, completion and SSE smoke and benchmark records. It is unexercised against a server; the llama.cpp and optional RAM comparisons remain pending.
- **T04 — Pi smoke script ready; provider not connected.** `scripts/radiance/pi-smoke.sh` creates a disposable provider configuration and checks a read-tool round trip. No live provider is configured or validated.

All five task scripts passed `bash -n`, and each produced its own timestamped log when inputs were missing. The plan records only status and evidence paths; detailed output stays in `logs/radiance/`.

A [published single-card benchmark](https://blog.mfilipe.eu/post/local-llm-qwen4-r9700/) reported 171 vs 85 tok/s generation and 8,069 vs 1,569 tok/s prompt processing during agent tasks (Radiance vs llama.cpp), using NVMe for Radiance. These are reference points, not throughput targets for SATA. Measure on the actual host before deciding whether to move the lookup table or buy storage.

## Install approach

The host is the right place for this pilot, but use the **pinned container** rather than building a native binary. It keeps the ROCm runtime isolated from the host and supplies the Radiance executable, plugin and `hfget.sh`. A source build adds compiler/ROCm setup without improving the SATA-vs-RAM question.

The current host user has no Docker socket permission. Do not broaden Docker access merely to run this pilot. Have the operator use the approved Docker route, or provide a root-approved image/container workflow. A native source install remains an alternative, but it is not the documented first choice.

The documented container workflow is scripted:

1. `scripts/radiance/install-container.sh` — verifies Docker access and pulls the pinned image (`RAD_IMAGE_REF`, a digest, never a floating tag).
2. `scripts/radiance/download-model.sh` — downloads the pinned `.rad` from the reviewed Hugging Face commit into `MODEL_DIR` with resume, then verifies its SHA-256 (host `curl`; no Docker needed).
3. `scripts/radiance/serve-container.sh` — serves the pinned container with `radiance.yaml` from the repo root. Copy `scripts/radiance/radiance.yaml.example` there first and fill in host, port, model and context (`MODEL_DIR` mounted read-only at `/models`, `/dev/kfd` + `/dev/dri`, render/video groups, `--init`, `--ulimit memlock=-1`). Stop the llama.cpp server first; keep the bind address at `127.0.0.1` unless another machine must reach the server.

Radiance reads its configuration from a YAML file; it does not accept the old `--model` command line. The config is no longer generated per run: `scripts/radiance/radiance.yaml.example` is the tracked template — copy it to the gitignored `radiance.yaml` in the repo root and fill in host, port, model path, context cap and ngram placement (`tp: 1`, `kv-cache-dtype: i8`, `max-num-seqs: 1` stay as-is unless a trial needs otherwise). The native `serve.sh` remains an alternative for a source-built binary.


Pin the exact Hugging Face commit and verify the published artifact checksum before serving. Do not substitute `unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_XL`; that GGUF belongs to the llama.cpp baseline and is not a Radiance container.

Keep the existing llama.cpp installation unchanged. Stop its server only for the Radiance measurement window so both engines get the same GPU, then restore it afterward. With approximately 20 GiB available RAM, skip the RAM-placement run; test Radiance with `ngram-placement: disk` against the llama.cpp GGUF.

## Scripts, logs, and progress

Copy `.env.radiance.example` to `.env.radiance` on the host and replace its placeholder paths and hashes. Every script automatically sources that file from the repository root. `MODEL_DIR` is the native Radiance model directory, not llama.cpp's `--hf` cache; `RAD_MODEL_ID` must match the model ID exposed by Radiance. Keep the real env file untracked.

- Before running any pilot command, add a rerunnable Bash script for it under `scripts/radiance/`. Cover preflight, artifact setup and verification, start/stop, API checks, benchmark runs, and Pi validation. No ad hoc execution commands in the plan. Keep interactive steps clearly identified and launch them through the corresponding script where applicable.
- Scripts emit plain log entries to stdout/stderr — under `radiance.service` systemd captures them into `/var/log/radiance.log`, and manual runs print to the terminal. Per-run scratch artifacts (config, handoff files, smoke workspace) go in a `mktemp -d` dir under `/tmp`. Record exit status in the plan; don't log secrets, tokens, or private prompts. (Superseded 2026-12-18: the earlier per-run `logs/radiance/<timestamp>` evidence dirs are no longer produced.)
- Update the plan with task status, a short outcome or blocker, and relative script/log paths only. Leave command output, diagnostics, and benchmark tables in the logs.

## Tasks

- [ ] **T01 — Preflight the Ubuntu GPU host.** Confirm R9700 (`gfx1201`), compatible host driver/ROCm and runtime, available memory, and the filesystem holding the model. Record platform and runtime versions. `TRAN=sata` and `ROTA=0` indicate SATA SSD; verify that this is the model's actual backing device, not just the boot drive.
  Put these checks in `scripts/radiance/preflight.sh` and run it on the Ubuntu GPU host, not in the Pi container. Take the existing model directory as input.

- [ ] **T02 — Pin and serve Radiance.** Follow the [upstream instructions](https://codeberg.org/StillDeadcode/radiance) for an approved Radiance release **2.6.0 or newer**. Pin the executable version or OCI image digest. Pin the model repository revision and verify the artifact checksum. Start with [`qwen4-35b-a3b-iq4r-v4-df2-1215.rad`](https://huggingface.co/StillDeadcode/qwen4-35b-a3b-iqr-v4): **40.5 GiB on disk**, ~21.5 GiB estimated model VRAM with its ~19 GiB n-gram table off VRAM, and a bundled DFlash2 drafter. Leave additional headroom for runtime and KV cache. Mount the artifacts read-only if containerizing. Use the pinned release's exact option names; start with text only, `tp: 1`, `kv-cache-dtype: i8`, `ngram-placement: disk`, 32K max context and one active request. Bind to loopback for host testing. Verify model discovery, non-streaming completion, and SSE streaming.

- [ ] **T03 — Benchmark SATA, optional RAM, and llama.cpp.** Compare Radiance disk placement on SATA, Radiance system-RAM placement if there is sufficient free RAM, and llama.cpp with a comparable Qwen4 4-bit GGUF. A related Radiance setup needed about **26 GiB free** for the RAM placement; treat that as a starting estimate, not a guarantee. Skip that run if it would risk swap or OOM. Use the same short and long prompts (e.g. ~12K or ~32K input that fits with output headroom), output cap, thinking setting, and concurrency. Record versions, quantizations, speculation settings, and cold vs warm state. Run at least three repetitions per configuration; report medians for time to first token, prompt and generation tok/s, and total latency. Note peak RAM/VRAM, swap, and disk activity. Run one real coding task through each viable configuration and check correctness. The drafters and quants differ, so the results compare setups, not engines in isolation. If SATA loses and RAM placement is unsafe, keep llama.cpp; NVMe remains an optional follow-up.

- [ ] **T04 — Connect Pi and record the outcome.** Set up an approved private route if Pi runs in a separate container; do not broadly open the proxy, disable TLS verification, or expose Radiance publicly. Require authentication outside the trusted single-user boundary. Use a script from Pi's network context to verify `/v1/models` and both ordinary and streaming `/v1/chat/completions` responses; use approved credentials if configured. Add an opt-in provider to machine-local `models.json` using `api: openai-completions`, the exact ID returned by `/v1/models`, and the tested context/output limits. Keep any key in the environment. In a disposable workspace, use `/model` to select Radiance, verify streaming, and check a harmless tool call and continuation after its result. Verify thinking settings rather than assuming OpenAI compatibility covers them. Record the selected setup and limits in the timestamped evidence. Update this plan with the outcome and evidence paths only. Rollback is to switch back to llama.cpp and stop Radiance.

## Acceptance

Run T01 → T02 → T03 → T04. Save the measured SATA outcome, the RAM result or why it was skipped, and the recommendation with reproducible settings in timestamped logs; link them from the progress update. Pi must stream and complete a tool round trip, or the report must identify the blocker and retain llama.cpp. Increase context only after the initial configuration is stable. This is a docs and local-configuration pilot, with no repo version bump or default model change.
