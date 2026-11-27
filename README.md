# genctl

Обвязка (wrapper) для движка генерации изображений
[TheNoise](https://github.com/lemonade-sdk/thenoise) с предконфигурированными
профилями. Пульт в духе llmctl: `start/stop/status/watch`, контейнер podman
на ROCm-машине (цель — che-evo, Strix Halo gfx1151).

```sh
git clone <repo> && cd genctl
./genctl start anima            # ~6 GB весов, сервер на :8090, UI по LAN
./genctl gen "a fox walking in the snow" --out fox.png
./genctl watch                  # дашборд: Сервер / Очередь / Железо / Скорость
./genctl stop
```

Профили v1: `anima` (Anima Turbo), `qwen21-int8` (Qwen-Image-2.1 Turbo
INT8-ConvRot). См. `./genctl` (usage), [SPEC.md](SPEC.md) — архитектура и
границы, [AGENTS.md](AGENTS.md) — контракт разработки.

Статус: **реализация v1 завершена** (36 bats-тестов + shellcheck/shfmt
зелёные); живая приёмка на evo — впереди (EXP по GO пользователя).
