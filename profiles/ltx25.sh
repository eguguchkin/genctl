# ── профиль: LTX 2.5 22B distilled int8 (video) ──────────────────────────────
# Видео со СГЕНЕРЁННЫМ синхронным звуком (mp4/AAC): T2V, I2V и FLF2V (первый
# + последний кадр). Дистиллят 22B: 8 шагов Euler + 3 шага spatial refinement,
# guidance 1.0; размеры кратны 64 px, кадры 8n+1. bf16-монолит (~44 GiB) на
# машину не влезает — только int8. Медиум video: gen/edit отказывают,
# работает genctl video.
# ПРАКТИЧЕСКИЙ ЛИМИТ машины (наблюдение пользователя 2026-11-29): клип
# 193f × 768×512 поднял RAM до 59.2/59.5 GiB — пик декода/энкода лёг на
# стену поверх ~37 GiB весов. Длиннее ~8 с — снижай разрешение (--size
# 512x320 и меньше) или жди OOM-kill контейнера посреди задачи.
# Файлы: thenoise docs/models/ltx.md; всё из comfyicu/LTX-2.5 (не gated).
GENCTL_PROFILE_ID=ltx25
GENCTL_PROFILE_DESC="LTX 2.5 22B distilled int8 — video with audio T2V/I2V/FLF2V (video)"
GENCTL_MEDIUM=video
GENCTL_MODEL_GB=37 # ~36.9 GiB: DiT 20 + Gemma4-12b 14.3 + VAE 1.4+0.3 + upscale 0.9
GENCTL_RAM_GATE_GIB=42
GENCTL_MODEL_DIR=ltx-2.5
GENCTL_CHECK_FILE=ltx-2.5/diffusion_models/ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model ltx25 --int8-convrot"
GENCTL_SERVE_ARGS="--dit @MODELS@/ltx-2.5/diffusion_models/ltx-2.5-22b-distilled-transformer-comfy-int8-convrot.safetensors --vae @MODELS@/ltx-2.5/vae/ltx-2.5-video-vae-conv-bf16.safetensors --audio-vae @MODELS@/ltx-2.5/vae/ltx-2.5-audio-vae-bf16.safetensors --spatial-upscaler @MODELS@/ltx-2.5/latent_upscale_models/ltx-2.5-latent-spatial-upscaler-x2-bf16-1.0.safetensors --text-encoder @MODELS@/ltx-2.5/text_encoders/gemma4-12b-with-proj-ltx-2.5-comfy-int8-convrot.safetensors"
# смоук: минимум лестницы (8n+1), released-шаги; размер кратен 64.
# GENCTL_VIDEO_* не задаём: released-рецепт ltx — движковый дефолт (8×1.0).
GENCTL_SMOKE_FRAMES=9
GENCTL_SMOKE_STEPS=8
GENCTL_SMOKE_GUIDANCE=1.0
GENCTL_SMOKE_SIZE=512x512
GENCTL_SMOKE_TIMEOUT=900 # первый клип = компиляция 22B, минут 10 потолок
