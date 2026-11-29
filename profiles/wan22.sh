# ── profile: Wan 2.2 TI2V-5B FastWan turbo int8 (video) ─────────────────────
# The engine's light video model: T2V and I2V in one DiT, native 1280×704 ·
# 33 frames · 24 fps. The checkpoint is a 4-step distill (CFG 1.0): the
# engine default is the base recipe (12 steps CFG 5.0), which produces an
# "acidic" frame on the distill (EXP-V1 fact) — hence GENCTL_VIDEO_* bakes
# the turbo recipe into every request.
# Medium video: gen/edit refuse with a recipe, genctl video works.
# Files: thenoise docs/models/wan22.md; int8 repacks — thenoise-ai/diffusion-
# models (not gated).
GENCTL_PROFILE_ID=wan22
GENCTL_PROFILE_DESC="Wan 2.2 TI2V-5B FastWan turbo int8 — video T2V/I2V (video)"
GENCTL_MEDIUM=video
GENCTL_MODEL_GB=13 # ~12.3 GiB: DiT 4.7 + UMT5 int8 6.3 + VAE 1.3
GENCTL_RAM_GATE_GIB=18
GENCTL_MODEL_DIR=wan22
GENCTL_CHECK_FILE=wan22/split_files/diffusion_models/fastwan2.2_ti2v-5b_int8_convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model wan22 --int8-convrot"
GENCTL_SERVE_ARGS="--dit @MODELS@/wan22/split_files/diffusion_models/fastwan2.2_ti2v-5b_int8_convrot.safetensors --text-encoder @MODELS@/wan22/split_files/text_encoders/umt5_xxl_int8_convrot.safetensors --vae @MODELS@/wan22/split_files/vae/wan2.2_vae.safetensors"
# the distill's turbo recipe (the engine default is base — sour on it)
GENCTL_VIDEO_STEPS=4
GENCTL_VIDEO_GUIDANCE=1.0
# smoke: the codec-ladder minimum (4n+1), the turbo recipe, slightly below native
GENCTL_SMOKE_FRAMES=5
GENCTL_SMOKE_STEPS=4
GENCTL_SMOKE_GUIDANCE=1.0
GENCTL_SMOKE_SIZE=704x480
GENCTL_SMOKE_TIMEOUT=900 # the first clip = compilation, ~10 min ceiling
