# ── profile: Fibo 2.0 edit-turbo INT8-ConvRot (Bria) ─────────────────────────
# gen+edit in one checkpoint; Edit Elo 1087 (above qwen21), T2I 1037.
# Paths — docs/models/fibo2.md + download.py (_fibo2_jobs, default edit-turbo).
GENCTL_PROFILE_ID=fibo2-int8
GENCTL_PROFILE_DESC="Fibo 2.0 edit-turbo INT8-ConvRot (gen+edit)"
GENCTL_MODEL_GB=14
GENCTL_RAM_GATE_GIB=19
GENCTL_MODEL_DIR=fibo2
GENCTL_CHECK_FILE=fibo2/diffusion_models/fibo2_edit_turbo_int8_convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model fibo2 --int8-convrot"
GENCTL_SERVE_ARGS="--dit @MODELS@/fibo2/diffusion_models/fibo2_edit_turbo_int8_convrot.safetensors --vae @MODELS@/fibo2/vae/flux2-vae.safetensors --text-encoder @MODELS@/fibo2/text_encoders/qwen3vl_4b_int8_convrot.safetensors"
