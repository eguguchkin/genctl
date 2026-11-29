# ── profile: LTX 2.5 22B distilled int8 (video) ──────────────────────────────
# Video with GENERATED synchronized audio (mp4/AAC): T2V, I2V and FLF2V
# (first + last frame). A 22B distill: 8 Euler steps + 3 spatial-refinement
# steps, guidance 1.0; sizes are multiples of 64 px, frames 8n+1. The bf16
# monolith (~44 GiB) does not fit the machine — int8 only. Medium video:
# gen/edit refuse, genctl video works.
# THE MACHINE'S PRACTICAL LIMIT (user observation 2026-11-29): a
# 193f × 768×512 clip pushed RAM to 59.2/59.5 GiB — the decode/encode peak
# hit the wall on top of ~37 GiB of weights. Longer than ~8 s — lower the
# resolution (--size 512x320 and below) or expect an OOM-kill of the
# container mid-job.
# Files: thenoise docs/models/ltx.md; everything from comfyicu/LTX-2.5 (not gated).
GENCTL_PROFILE_ID=ltx25
GENCTL_PROFILE_DESC="LTX 2.5 22B distilled int8 — video with audio T2V/I2V/FLF2V (video)"
GENCTL_MEDIUM=video
GENCTL_MODEL_GB=37 # ~36.9 GiB: DiT 20 + Gemma4-12b 14.3 + VAE 1.4+0.3 + upscaler 0.9
GENCTL_RAM_GATE_GIB=42
GENCTL_MODEL_DIR=ltx-2.5
GENCTL_CHECK_FILE=ltx-2.5/diffusion_models/ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model ltx25 --int8-convrot"
GENCTL_SERVE_ARGS="--dit @MODELS@/ltx-2.5/diffusion_models/ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors --vae @MODELS@/ltx-2.5/vae/ltx-2.5-video-vae-conv-bf16.safetensors --audio-vae @MODELS@/ltx-2.5/vae/ltx-2.5-audio-vae-bf16.safetensors --spatial-upscaler @MODELS@/ltx-2.5/latent_upscale_models/ltx-2.5-latent-spatial-upscaler-x2-bf16-1.0.safetensors --text-encoder @MODELS@/ltx-2.5/text_encoders/gemma4-12b-with-proj-ltx-2.5-comfy-int8-convrot.safetensors"
# smoke: the ladder minimum (8n+1), released steps; size a multiple of 64.
# No GENCTL_VIDEO_*: the released ltx recipe IS the engine default (8×1.0).
GENCTL_SMOKE_FRAMES=9
GENCTL_SMOKE_STEPS=8
GENCTL_SMOKE_GUIDANCE=1.0
GENCTL_SMOKE_SIZE=512x512
GENCTL_SMOKE_TIMEOUT=900 # the first clip = 22B compilation, ~10 min ceiling
