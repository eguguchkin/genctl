# ── profile: Krea 2 Turbo INT8-ConvRot ───────────────────────────────────────
# The line's quality anchor (T2I Elo ~1020–1035), no edit; slower (~19–26
# s/image on Strix Halo per the docs). Paths — download.py (_krea2_jobs, int8
# DiT + qwen VAE + qwen3vl_4b_bf16 TE).
GENCTL_PROFILE_ID=krea2-int8
GENCTL_PROFILE_DESC="Krea 2 Turbo INT8-ConvRot (gen, quality)"
GENCTL_MODEL_GB=20
GENCTL_RAM_GATE_GIB=25
GENCTL_MODEL_DIR=krea2
GENCTL_CHECK_FILE=krea2/diffusion_models/krea2_turbo_int8_convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model krea2 --int8-convrot"
GENCTL_SERVE_ARGS="--dit @MODELS@/krea2/diffusion_models/krea2_turbo_int8_convrot.safetensors --vae @MODELS@/krea2/vae/qwen_image_vae.safetensors --text-encoder @MODELS@/krea2/text_encoders/qwen3vl_4b_bf16.safetensors"
