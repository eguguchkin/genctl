# ── profile: Wan 2.2 T2V-A14B 4-step int8 (video) ────────────────────────────
# The quality video model: two experts (high/low-noise), swapped at the
# sigma boundary — on the machine's 59.5 GiB both stay resident (the doc
# warns about 32 GiB cards). Native 832×480 · 33 frames · 16 fps. The
# checkpoint is a 4-step turbo pair (published as int8-convrot only): the
# engine default is the base recipe (40 steps CFG 4.0), which goes sour on
# the turbo (EXP-V1 fact: a forced job ran 9/40) — GENCTL_VIDEO_* bakes the
# turbo recipe into the request.
# Medium video: gen/edit refuse, genctl video works.
# Files: thenoise docs/models/wan22.md; int8 repacks — thenoise-ai/diffusion-
# models (not gated). Fetched into the same wan22/ (the 5B and 14B live
# side by side; the shared UMT5 int8 is not re-downloaded).
GENCTL_PROFILE_ID=wan22-14b
GENCTL_PROFILE_DESC="Wan 2.2 T2V-A14B 4-step int8 (two experts) — video (video)"
GENCTL_MEDIUM=video
GENCTL_MODEL_GB=34 # ~33.5 GiB: 2×13.5 experts + UMT5 int8 6.3 + VAE 0.2
GENCTL_RAM_GATE_GIB=40
GENCTL_MODEL_DIR=wan22
GENCTL_CHECK_FILE=wan22/split_files/diffusion_models/wan2.2_t2v_high_noise_14B_4step_int8_convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model wan22-14b --int8-convrot"
GENCTL_SERVE_ARGS="--dit @MODELS@/wan22/split_files/diffusion_models/wan2.2_t2v_high_noise_14B_4step_int8_convrot.safetensors --dit-low @MODELS@/wan22/split_files/diffusion_models/wan2.2_t2v_low_noise_14B_4step_int8_convrot.safetensors --text-encoder @MODELS@/wan22/split_files/text_encoders/umt5_xxl_int8_convrot.safetensors --vae @MODELS@/wan22/split_files/vae/wan_2.1_vae.safetensors"
# the distill's turbo recipe (the engine default is base 40×4.0 — sour on it)
GENCTL_VIDEO_STEPS=4
GENCTL_VIDEO_GUIDANCE=1.0
# smoke: the codec-ladder minimum (4n+1), the turbo recipe
GENCTL_SMOKE_FRAMES=5
GENCTL_SMOKE_STEPS=4
GENCTL_SMOKE_GUIDANCE=1.0
GENCTL_SMOKE_SIZE=832x480
GENCTL_SMOKE_TIMEOUT=900 # the first clip = compiling the two experts
