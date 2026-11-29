# genctl — a remote control for TheNoise on Strix Halo

**genctl** wraps the [TheNoise](https://github.com/lemonade-sdk/thenoise)
generation engine and turns deploying it on an **AMD Strix Halo (ROCm
gfx1151, 64 GiB unified memory)** machine into a single command: dependency
install, weight download, container start with tuned settings, readiness
checks, autostart, and live monitoring.

## Why it exists

TheNoise is a strong engine, but deploying it by hand is a chain of steps on
every machine: install podman and get into the GPU groups, pull the weights
(Hugging Face, some gated), guess the serve flags, pick a generation recipe
(turbo distills go sour on base settings and need their own steps and CFG),
set up autostart, and find some way to watch the live queue.

genctl closes all of that at once:

- **Bare Ubuntu to a running stack in one command.** Missing pieces are
  installed idempotently and targeted (podman via apt, user into the GPU
  group — with an honest "re-login required"); then the tool downloads the
  weights, starts the container, waits for readiness, runs a smoke test, and
  enables autostart (systemd user units + watchdog).
- **Aimed at Strix Halo / 64 GiB.** The target machine has unified memory
  (the iGPU eats the same RAM as the system): every profile carries its own
  RAM gate — a start is only allowed with enough headroom, so you don't hit
  OOM mid-job. NVIDIA and other accelerators are not targeted.
- **Tuned settings.** Each model ships in its optimal form: int8-convrot
  checkpoints (memory savings without visible quality loss), tuned step/CFG
  recipes (turbo recipes are baked into the request automatically), the
  image pinned to an exact tag (never latest), and proven smoke scenarios
  for each medium — image, 3D mesh, and video.
- **Monitoring out of the box.** The `genctl watch` dashboard: engine state,
  hardware (temps/CPU/GPU/RAM), live job progress, per-mode speed, and the
  container log tail.

Models (medium `image` — pictures, `mesh` — 3D, `video` — clips):

| Profile | Model | Download | RAM gate | What it does |
|---|---|---|---|---|
| `anima` | Anima Turbo | ~6 GB | 10 GiB | tiny and fast (gen) |
| `klein4b-int8` | Flux.2 Klein 4B int8 | ~12 GB | 16 GiB | gen+edit, 4 steps — the fastest |
| `qwen21-int8` | Qwen-Image-2.1 Turbo INT8 | ~16 GB | 22 GiB | gen+edit |
| `fibo2-int8` | Fibo 2.0 edit-turbo INT8 | ~14 GB | 19 GiB | gen+edit |
| `krea2-int8` | Krea 2 Turbo INT8 | ~20 GB | 25 GiB | gen, quality anchor |
| `mageflow-int8` | Mage-Flow Turbo INT8 | ~18 GB | 23 GiB | gen, max speed |
| `mageflow-edit-int8` | Mage-Flow Turbo edit int8 | ~14 GB | 23 GiB | image editing (edit) |
| `flux3-int8` | Flux.3 Image Klein INT8 | ~11 GB | 15 GiB | gen+edit, gated HF (token needed) |
| `hunyuan3d21` | Hunyuan3D 2.1 shape | ~7 GB | 12 GiB | image → 3D mesh .glb/.obj/.stl |
| `wan22` | Wan 2.2 TI2V-5B | ~13 GB | 18 GiB | video T2V/I2V, 4 steps |
| `wan22-14b` | Wan 2.2 A14B (2 experts) | ~34 GB | 40 GiB | video, quality |
| `ltx25` | LTX 2.5 22B int8 | ~37 GB | 42 GiB | video **with audio**, T2V/I2V/FLF2V |

One model runs at a time — switching a profile is an explicit `stop` +
`start`.

Command-line generation — one line, no API or curl:

```sh
./genctl gen "a fox walking in the snow" --out fox.png
./genctl edit fox.png "put a red knitted scarf on the fox"
./genctl mesh photo.png --out chair.glb        # hunyuan3d21 profile
./genctl video "a fox walking through snow, cinematic" --frames 33
```

## Install and upgrade

Requirements: Ubuntu, git, python3; an AMD machine with `/dev/kfd` and
`/dev/dri` (ROCm gfx1151 — Strix Halo); 64 GiB RAM (the gates are tuned for
it; on 32 GiB only the light profiles fit).

```sh
git clone <repo> && cd genctl
./genctl start anima     # first install: ~6 GB of weights + compilation, then
                         # "Ready" with the API/UI URLs
```

On the first start on a bare system the tool will: install podman (sudo —
targeted, only when missing), add the user to the GPU group (if `/dev/kfd`
is not accessible — it asks for a re-login and a retry), download the
profile weights, start the container with a **pinned image**
(`ghcr.io/lemonade-sdk/thenoise:<version>-gfx1151`, never `latest`), wait
for `/health`, run a smoke generation, and enable autostart. For gated
models (HF gated, currently only `flux3-int8`) it will ask for an HF token
with hidden input, or provide it up front: `./genctl pull flux3-int8
--hf-token hf_…` (you also need to accept the model license on its page
once).

**The "everything in one folder" principle**: the clone is the whole stack.
Code — `genctl`, `core/`, `profiles/`; data — only inside `.data/` (weights —
`models/`, produced files — `output/`, logs — `logs/`); the active
profile/port — `.env`. Nothing scattered across the system except the
unavoidable: user systemd units (`~/.config/systemd/user/`), the podman
image, and the `genctl-cache` compile-cache volume — all of it is removed by
`genctl uninstall`.

**Upgrade**: `git pull` — that's it. Code and profiles arrive from git;
weights and settings are untouched. Upgrading the engine image itself is an
explicit step: the version is pinned in the profiles and bumped deliberately
(a new image = recompilation, the first generation after it is slower).

## Usage

**Start and stop.**

```sh
./genctl start <profile> [--port N] [--bind A] [--no-autostart] [--yes] [--hf-token T]
./genctl stop
```

`start` is the whole pipeline: preflight (dependencies, GPU access, port,
RAM gate) → fetch missing weights → container → wait for `/health` (the
first model load is minutes of compilation) → smoke → autostart units →
write the canon into `.env`. `stop` is a clean stop + a "stopped manually"
marker: the watchdog stays silent and a machine reboot will not bring the
stack up. Autostart survives a reboot as long as there was no explicit
`stop`.

**Observation.**

```sh
./genctl status [--json]   # alive? model? queue
./genctl watch             # dashboard (terminal); pause p, quit q
./genctl logs [-f] [-n N]  # container logs
./genctl profiles          # profile table: size, gate, description
```

The dashboard shows the Engine / Hardware / Metrics / Speed / Logs panels:
uptime, model, temperatures and RAM, live job progress, seconds per
image/step, and the log tail.

**Generation.**

```sh
./genctl gen "prompt" [--out F] [--steps N] [--seed N] [--size WxH] [--profile P]
./genctl edit <image> "instruction" [--out F] [--steps N] [--seed N]
```

`gen` and `edit` only work through a **live** server and its queue — they do
not start it themselves (a start is minutes of compilation, always an
explicit step). The result lands in `--out` (default `.data/output/`), the
resolved seed is printed back; progress is visible in `watch`. `edit` takes
png/jpg/webp input and needs an edit-capable model — genctl checks the live
model's capabilities and refuses with a recipe otherwise (edit profiles:
klein4b-int8, qwen21-int8, fibo2-int8, flux3-int8, mageflow-edit-int8).

**3D and video** (on the matching profile — see the table above):

```sh
./genctl mesh <image> [--out F.glb] [--format glb|obj|stl]
./genctl video "prompt" [--image F] [--end-image F] [--frames N] [--fps N]
              [--steps N] [--guidance F] [--seed N] [--size WxH] [--format mp4|webm]
```

`mesh` turns an image into a printable mesh; `video` makes a clip (with
audio on ltx25); `--image` makes the first frame from your picture (I2V),
`--end-image` pins the last one too (FLF2V). Step/CFG recipes for turbo
models are injected from the profile automatically.

**Download weights without starting** (`pull` — handy to do in advance,
idempotent):

```sh
./genctl pull <profile> [--hf-token T]
```

**Diagnostics and removal.**

```sh
./genctl doctor           # GPU groups, podman, port, RAM, disk, image, weights, units
./genctl ui               # built-in web-UI URL
./genctl uninstall [--purge-models] [--purge-image] [--yes]
```

`doctor` is a one-shot environment check with an OK/WARN/FAIL list.
`uninstall` removes the machine bindings (units, container, markers);
`--purge-models` also removes `.data/models`, `--purge-image` deletes the
podman image; the clone and the rest of `.data` are untouched.

- engine: [TheNoise](https://github.com/lemonade-sdk/thenoise) — its HTTP API
  (`/text2image`, `/jobs/*`, `/mesh`, `/video`) is fully usable directly too.
