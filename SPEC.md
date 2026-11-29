# SPEC — genctl: a remote control for TheNoise (images, 3D meshes, video) on Strix Halo

Status: **draft** — awaiting user approval.

> The user-facing side — why the product exists, installation, commands, the
> current profile table — lives in [README.md](README.md). This document is
> the architecture, contracts, and live facts for development; anything
> described in README is not duplicated here.

## 1. What it is

genctl is a single remote control for the
[TheNoise](https://github.com/lemonade-sdk/thenoise) generation engine on an
AMD **Strix Halo** machine (64 GiB unified memory, gfx1151, rootless podman).
The user's pain: the thenoise CLI demands long checkpoint paths and knowledge
of the right defaults. genctl hides that behind **profiles**:

```sh
git clone <repo> && cd genctl && ./genctl start anima     # bare Ubuntu, one command
```

**Machine exclusivity** is controlled by the **user**: genctl knows nothing
about other stacks and never touches them — there is no automatic
stop/restore on genctl's side. The unified 64 GiB RAM pool of Strix Halo is
shared by everything; genctl, for its part, enforces a RAM gate and refuses
to start with a "free up memory" recipe when memory is short (what exactly
to stop is the user's call).

## 2. Invariants

- **I1 — bare Ubuntu in one command**: `./genctl start <profile>`;
  bootstrap installs what is missing idempotently (targeted sudo: podman,
  render/video groups when `/dev/kfd`/`/dev/dri` are present, an honest
  "re-login required"). Python3 is assumed present (Ubuntu).
- **I2 — scenario acceptance without manual fixes**.
- **I3 — deploy/runs on the machine come from GitHub only** (clone → pull;
  tar/cp from a workspace is forbidden).
- **I4 — the image is pinned to an exact tag** (`<version>-gfx1151`), not
  latest; an upgrade = an explicit pin bump in the repo.

## 3. Language and layout

POSIX-compatible bash (shellcheck + shfmt + bats, `set -euo
pipefail`), python3-stdlib — for the watch TUI only. No dependencies beyond
Ubuntu base (no jq/yaml; the thenoise JSON recipes are the Lemonade format
and are not reused).

```text
genctl                    # dispatcher (the USAGE block = help)
core/                     # engine-independent lifecycle: preflight, bootstrap,
                          # container, health, units/autostart, state
profiles/<id>.sh          # profile file: GENCTL_* variables
core/py/watch.py          # watch TUI panel (host side)
core/opt/                 # mounted INTO the container: logsite/ (the logging
                          # level), hf-fetch.py (gated downloads) → /opt/*
core/tpl/                 # templates: systemd units, smoke_mesh.png (a POST
                          # fixture — not a mount)
.env                      # the active profile's canon (at the clone root)
.data/                    # machine state (gitignored): models/, output/,
                          # logs/, hf-token, the explicit-stop marker
```

## 4. Profile

A file `profiles/<id>.sh` with variables (no positional fields):

| Variable | Meaning |
|---|---|
| `GENCTL_PROFILE_ID` / `GENCTL_PROFILE_DESC` | id and description (both required) |
| `GENCTL_MODEL_GB` | download size (pull forecast; required, integer) |
| `GENCTL_RAM_GATE_GIB` | RAM gate: start allowed only with free RAM ≥ threshold (required, integer) |
| `GENCTL_MODEL_DIR` | subdirectory under `/models` (required) |
| `GENCTL_CHECK_FILE` | the main weights-file path relative to `/models` (required; the "is it downloaded?" check for pull/smoke/doctor) |
| `GENCTL_DOWNLOAD_ARGS` | arguments for `scripts/download.py` inside the container |
| `GENCTL_DOWNLOAD_CMD` | a full podman-args override for models outside download.py (flux3); macros: `@MODELS@` → host weights dir, `@ENVFILE@` → the `--env-file` with HF_TOKEN, `@SCRIPT@` → mounts `core/opt/hf-fetch.py`. Exactly one of DOWNLOAD_ARGS/DOWNLOAD_CMD is required |
| `GENCTL_SERVE_ARGS` | thenoise serve arguments; `@MODELS@` → the `/models` mount point (required) |
| `GENCTL_MEDIUM` | medium: `image` (gen/edit), `mesh` (`genctl mesh`) or `video` (`genctl video`); default `image`, validated by `profile_load` |
| `GENCTL_HF_GATED` | `1` = gated repo: `start`/`pull` require an HF token (see HF token below) |
| `GENCTL_VIDEO_STEPS` / `GENCTL_VIDEO_GUIDANCE` | the clip recipe `genctl video` sends by default (a user `--steps/--guidance` overrides it). Video profiles only: distills need a turbo recipe — the engine default is always the base recipe and goes sour on a distill (a live fact) |
| `GENCTL_SMOKE_FRAMES/STEPS/GUIDANCE/SIZE/TIMEOUT` | smoke parameters of media profiles (video: the minimum of the frame ladder; TIMEOUT 900 — the first clip is compilation) |

`profile_load` validates: the id matches the file name, the required fields
above are non-empty, the two sizes are integers, exactly one of
DOWNLOAD_ARGS/DOWNLOAD_CMD is set, MEDIUM ∈ image/mesh/video (default image).

### Profiles

The current profile table (id, model, download size, RAM gate,
capabilities) — [README.md](README.md). Only the field contract above lives
here.

Exact checkpoint paths — from `docs/models/*.md` and `scripts/download.py`;
live path facts — verified on the target machine.

### HF token (optional)

A file `$DATA_DIR/hf-token` (chmod 600, outside git): when present, the
download container receives it mounted at `/root/.cache/huggingface/token` —
speeds HF up and opens gated repos (flux3). A profile with
`GENCTL_HF_GATED=1` requires a token: when absent, `start`/`pull` ask for it
with hidden input (TTY) and store it in this file; without a TTY (scripts/CI)
they refuse with a recipe (an hf.co read token + accepted model license +
manual file write). The token can also be set or refreshed explicitly:
`--hf-token T` on `start`/`pull` (both forms — `--hf-token T` and
`--hf-token=T`; the value is written to the same file; it lands in
argv/shell history — fine on a single-user machine; for hidden input, `rm`
the file and retry). When a gated profile's download fails, the die message
suggests exactly the token refresh (the typical case — a stale token or an
unaccepted license).

## 5. Container

- Image: `ghcr.io/lemonade-sdk/thenoise:<pin>-gfx1151` (v0.17.0 at the time
  of writing; verify the tag exists with `podman manifest inspect` during
  acceptance).
- Runtime — **rootless podman** (the target machine's canon); no compose —
  a single-service stack = one `podman run`.
- Arguments: `--device /dev/kfd --device /dev/dri`, group by runtime:
  rootless podman → `--group-add keep-groups` (a numeric gid does not map to
  the host group inside userns — a live fact), rootful → `--group-add <gid
  render>`, `--security-opt seccomp=unconfined`, `--ipc=host`.
- Mounts: `.data/models → /models` (rw — the container downloads weights
  itself via download.py), the named volume `genctl-cache → /cache`
  (job artifacts), `.data/output → /output`.
- Network: `-p 8090:8000`, bind **0.0.0.0** (LAN: API and web-UI). Container
  name `genctl-<profile>`.
- The web-UI is built into thenoise (root `/`); genctl builds no UI of its
  own — `genctl ui` prints `http://<host>:8090/`.

## 6. Commands

The user-facing description of commands (flags, examples, behavior) —
[README.md](README.md, "Usage"). Only the contracts README does not have:

- `start`: the pipeline preflight → RAM gate → pull → container → **canon**
  (written right after the container is up, so `status`/`ui` stay meaningful
  during the minutes of compilation) → `/health` → smoke → units. Failures:
  the RAM gate with a "free up memory" recipe (what to stop is the user's
  call), a busy port, an unknown profile. `stop`: units down + a stop marker
  (§7); not running → "not running", rc 0.
- All generations (`gen`/`edit`/`mesh`/`video`) go through a live server and
  its `/jobs/<medium>` queue only (they never start the server); base64
  bodies go through stdin only (a live fact). Medium gates are mutual: the
  wrong profile → refusal with a switching recipe.
- `gen`/`edit`: `/jobs/text2image` and `/jobs/edit`; `edit` — png/jpg/webp
  input only, output size set by the first image, and the live model must be
  edit-capable: the client checks `capabilities.image.i2i` from `/health`
  (i2i=false → refusal with a recipe; an unrecognized schema passes — the
  server stays the judge). A non-`image` medium → refusal with a recipe
  (`genctl mesh` / `genctl video`).
- `video`: frames round up to the codec ladder; the turbo step/CFG recipe
  comes from the profile automatically (a live fact: the engine default is
  the base recipe, which produces an "acidic" frame on a distill).
- `pull`: idempotent; a gated profile without a token → hidden input (TTY)
  or a recipe; 401/403 during download → die with the `--hf-token` advice.
- `uninstall [--purge-models] [--purge-image]`: units, container, volume,
  markers; the clone and `.data` untouched (except explicit purges).

Switching a profile = `genctl stop && genctl start <another>` (thenoise
loads one model at a time; no "stop the old one inside start" automatism —
explicitness).

## 7. Lifecycle and autostart

- User systemd units: `genctl.service` (+ a 1-min `-watchdog.timer`) and
  linger. The watchdog restarts a crashed container. `genctl.service` is
  deliberately NOT enabled (only the timer is): a reboot must not raise the
  container against the stop marker.
- An explicit `genctl stop` drops a stop marker: the watchdog stays silent
  and there is no autostart after a machine reboot. `genctl start` clears
  the marker.
- Health: polling `GET /health` (200 = ready; model load can take minutes —
  a 20-min ceiling with a progress line, then FAIL with log-based
  diagnostics). The schema is a live fact: `models[]` +
  `capabilities.image.i2i` (edit), not `model`/`editing`.
- Smoke after health: one small generation via the API — image: POST
  `/text2image` with prompt+512×512 only (the engine's own defaults apply);
  "SMOKE: OK" = the units are enabled. Mesh medium differs: POST
  `/mesh` (sync) with the repo image `core/tpl/smoke_mesh.png`, 4 steps, the
  response `.glb` — check for the "glTF" magic. Video: POST `/video` (sync),
  T2V without an image, the minimum of the codec ladder and released steps —
  profile-specific `GENCTL_SMOKE_FRAMES/STEPS/SIZE` (+
  `GENCTL_SMOKE_TIMEOUT=900`: the first clip is compilation), the response
  mp4 — the "ftyp" magic. ltx25 audio generation is alive and speech-capable:
  a Russian sentence from the prompt was voiced, the audio judged good
  (a live fact, user verdict 2026-11-29). Long ltx25 clips: the RAM peak hit the
  wall — 59.2/59.5 GiB on a 193f×768×512 clip (dashboard observation,
  a live fact): the gate of 42 protects the start, not the generation peak; for
  clips longer than ~8 s lower the resolution or expect OOM.

## 8. The `genctl watch` dashboard

python3-stdlib TUI (the frame: TUI in a terminal, a plain stream in a pipe,
`--selfcheck` for the battery). Panels: header (`genctl watch | host · port ·
profile`, interval, logs live/pause p, quit q) · Engine + Hardware (a
two-column top) · Metrics · Logs (`podman logs -f`,
vertical clip, WARN/Error colored). The only difference from the serve
panels is the Metrics content: diffusion instead of tokens. "Never '?' " — a
missing source/field → "—".

| Panel | Content | Source |
|---|---|---|
| Engine | Uptime, State, Model, Edit (yes/no), Weights disk, Compile cache (compile volume) | `/health`, podman, du |
| Hardware | CPU temp (k10temp), GPU temp/freq/load/power (amdgpu sysfs), RAM (a used/total bar) | `watch_hw.py` (faux-seam `GENCTL_SYSFS_*`) |
| Metrics | Generation (avg·last s/image), Step (avg·last s/step), Progress (step/of · stage), Queue, Generated (session: images · i2i by `resolved.mode`), Resolution | `/jobs`, job timings |
| Logs | live container tail | podman logs -f |

Temperatures: ≥80 °C yellow, ≥90 °C red; RAM ≥80/90 % — yellow/red. The warm
average: the first run after the server starts (torch.compile) is excluded
from the average. Jobs completed between panel restarts — "—" (honest, no
invention). A panel restart: Generation/Generated/Resolution are restored by
bootstrap from the `/jobs` history (started/completed), Step is not (the
server does not expose step timings) — an honest "—" until a live job.
`/health` is polled every HEALTH_EVERY ticks (and immediately when `/jobs`
disappears) — polling on every tick litters the access log; the GET /health
and GET /jobs access lines are filtered out of the Logs panel (everything
stays in the log file). The startup history is read by BOUNDED WINDOWS
anchored to the log's own nanosecond stamps: windows of 1000 raw records
walk backward via `--until` (INCLUSIVE — verified live on podman 5.7),
then ONE `podman logs -f --since T1` follows for the panel's lifetime. A
boundary stamp may hold several entries: a byte-equal body drops, an
unseen same-stamp entry is kept (two entries in one nanosecond is
near-impossible, but a wrong drop is unfixable while a near-dup is
visible). The widening loop exits on: 500 clean lines / a 10 s budget /
a short window (fewer raw lines than asked = the log's beginning, counted
before the guards). A naive full replay re-read the whole container log
on every panel start (linear in uptime); a naive raw `--tail` starved to
an empty panel when the window was all our own polling noise (~2000
lines/h while the panel is open). The frame is printed without a trailing `\n`.
A STEADY tick does not erase anything: just `ESC[H` and an in-place
overwrite of the whole W×H rectangle (the frame always fills the screen
exactly, every cell is rewritten — the screen never goes blank, no
flicker per tick; a curses-based TUI achieves the same via its diff). A full
erase (`ESC[2J ESC[H ESC[J`) happens only on the first frame, after a
terminal resize and after a failed tick. There is also never an erase at
the TAIL: without a trailing newline the cursor rests ON the border
corner after the draw, and a tail `\033[J` erases from the cursor
inclusively — it wiped exactly that corner every tick (the missing
bottom corner, 2026-11-29).
A live job's motion: the Progress line only (a bar from `/jobs`, a 1–2 s
tick). The tqdm bar in the podman log is NOT live: conmon buffers partial
lines and flushes them in one chunk on `\n` — a measured fact of 2026-11-27
(20 s of sampling, all fragments arrived at completion), so in Logs the bar
appears only after the job finishes.

Metrics: **s/image** (Generation — the main one) and **s/step** (Step —
from the live job's `progress.step` deltas plus the sampler's tqdm bar; no
time-based fading). The warm-duration average runs over the last 20 jobs.
Cold starts (torch.compile on the first run
after the server starts) are excluded from the averages via the `warm_done`
counter — not flagged separately in the UI.

- watch (plain) + smoke at start; the first acceptance run: PASS on both
  profiles (anima 4.8 s/1024×768, qwen21-int8 20.2 s; RAM facts; 10 defects
  fixed from live facts) — the report lives outside the public repo.

## 9. Tests and acceptance

- Internal: bats, faux stand-ins (podman/systemctl, planted on PATH by the
  suites that need them — real podman never runs in tests); shellcheck/shfmt
  in the gate. Suites flat `tests/NN_<name>.bats`.
- Acceptance on the target machine (on the user's GO, from the GitHub
  clone): preflight on a bare machine → `start anima` → smoke → `gen` →
  `watch` (plain) → stop → the autostart matrix (reboot/marker) →
  `start qwen21-int8` → smoke. Results — reports and raw captures — live
  outside the public repo.

## 10. v1 boundaries (not doing)

- Controlmap/upscale commands — not in v1 (the engine can do them; profile
  CLI flags can be added later without an architecture change). Mesh and
  video commands ARE in v1 — see §6.
- Local (non-container) thenoise runs, the docker runtime, several
  simultaneous profiles, our own web-UI, LoRA management, docker.

## 11. Risks

- The image's real entrypoint/layout may diverge from the docs (no live run
  verified — the container has no gfx1151); it surfaces at live acceptance
  and is fixed in `container.sh`.
- Pull speed through HF inside the container (16 GB) — parse download.py's
  stdout minimally (percent lines), do not rely on the format.
- The target machine's watchdog+linger may be occupied by units of the
  user's other stacks — genctl unit names must stay distinct; linger is
  already enabled (leave it, only verify). The RAM gate is the only
  mechanism protecting against two stacks running together; genctl's
  consumption forecast in the gate is conservative (weights + decode/compile
  headroom).
