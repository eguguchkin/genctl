# ── profile: Flux.2 Klein 4B int8 (image) ────────────────────────────────────
# The engine's fastest editor: 4 steps, guidance 1.0, and unlike turbo
# models a real edit (reference images + an instruction), reference-latent
# KV-cache (that needs a KV checkpoint — our int8 lacks it: edit works,
# just without the cache accelerator). Default 1024×1024 · 4 steps · CFG 1.0
# — the recipe matches the checkpoint, the engine default is truthful.
# Medium image: gen and edit work like on any image profile.
# Files: thenoise docs/models/flux2-klein.md; int8-DiT — wraps/FLUX.2-klein-
# 4B-INT8-ConvRot-ComfyUI, VAE/TE — Comfy-Org (not gated). The DiT lands
# flat, VAE/TE — into split_files/ (the repo layout recreated by download.py).
GENCTL_PROFILE_ID=klein4b-int8
GENCTL_PROFILE_DESC="Flux.2 Klein 4B int8 — 4 steps, gen+edit (image)"
GENCTL_MODEL_GB=12 # ~11.6 GiB: DiT int8 3.8 + Qwen3-4B 7.5 + VAE 0.3
GENCTL_RAM_GATE_GIB=16
GENCTL_MODEL_DIR=klein4b
GENCTL_CHECK_FILE=klein4b/flux-2-klein-4b-int8-convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model klein --variant 4b --int8-convrot"
GENCTL_SERVE_ARGS="--dit @MODELS@/klein4b/flux-2-klein-4b-int8-convrot.safetensors --vae @MODELS@/klein4b/split_files/vae/flux2-vae.safetensors --text-encoder @MODELS@/klein4b/split_files/text_encoders/qwen_3_4b.safetensors"
