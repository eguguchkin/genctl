# ── profile: Qwen-Image-2.1 Turbo INT8-ConvRot ───────────────────────────────
# gen+edit in one DiT; KV-cache automatic (thenoise docs/models/qwen-image-2.1.md).
# INT8-ConvRot: ~16 GB instead of ~30; file names — scripts/download.py
# (_qwen_image21_jobs, turbo + int8_convrot).
GENCTL_PROFILE_ID=qwen21-int8
GENCTL_PROFILE_DESC="Qwen-Image-2.1 Turbo INT8-ConvRot (gen+edit)"
GENCTL_MODEL_GB=16
GENCTL_RAM_GATE_GIB=22
GENCTL_MODEL_DIR=qwen_image21
GENCTL_CHECK_FILE=qwen_image21/diffusion_models/qwen_image_2.1_turbo_int8_convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model qwen-image-2.1 --int8-convrot"
GENCTL_SERVE_ARGS="--dit @MODELS@/qwen_image21/diffusion_models/qwen_image_2.1_turbo_int8_convrot.safetensors --vae @MODELS@/qwen_image21/vae/qwen_image_2.1_vae_bf16.safetensors --text-encoder @MODELS@/qwen_image21/text_encoders/qwen3vl_8b_int8_convrot.safetensors"
