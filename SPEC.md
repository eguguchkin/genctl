# SPEC — genctl: пульт TheNoise (генерация изображений) на evo

Статус: **draft** — на согласовании с пользователем.

## 1. Что это

genctl — единый пульт управления движком генерации изображений
[TheNoise](https://github.com/lemonade-sdk/thenoise) на машине **che-evo**
(Strix Halo 60 GiB, gfx1151, podman rootless; см. llm-lab `.dev/hosts.md`).
Пользовательская боль: thenoise-CLI требует длинные пути к чекпойнтам и
знание правильных дефолтов. genctl прячет это за **профилями**:

```sh
git clone <repo> && cd genctl && ./genctl start anima     # голая Ubuntu одной командой
```

Сестринский продукт — **llmctl** (LLM-движки, `/workspace/llmctl`): genctl
наследует его архитектуру и инварианты. **Продукты друг о друге ничего не
знают** — никакой автоматической остановки/возврата llmctl со стороны
genctl нет. Одновременная работа двух стеков упирается в единый пул RAM
Halo (60 GiB): эксклюзивность контролирует **пользователь**; genctl со
своей стороны ставит RAM-гейт и при нехватке памяти отказывает с рецептом
«освободи память» (чем — решение пользователя).

## 2. Инварианты (наследие llmctl)

- **И1 — голая Ubuntu одной командой**: `./genctl start <профиль>`;
  bootstrap идемпотентно ставит недостающее (sudo точечно: podman, группы
  render/video при наличии `/dev/kfd`/`/dev/dri`, честный «требуется
  перелогин»). Python3 считается присутствующим (Ubuntu).
- **И2 — сценарная приёмка без ручных корректировок** (как llmctl).
- **И3 — деплой/прогоны на машину только из GitHub** (клон → pull; tar/cp
  из воркспейса запрещены).
- **И4 — образ пинится точным тегом** (`<версия>-gfx1151`), не latest;
  апгрейд = явный bump пина в репо.

## 3. Язык и лейаут

POSIX-совместимый bash (как llmctl: shellcheck + shfmt + bats, `set -euo
pipefail`), python3-stdlib — только watch-TUI. Зависимостей сверх Ubuntu
base нет (jq/yaml не используются; JSON-рецепты thenoise — формат Lemonade,
не переиспользуются).

```text
genctl                    # диспетчер (USAGE-блок = help)
core/                     # движко-независимое ЖЦ: preflight, bootstrap,
                          # container, health, units/autostart, state
profiles/<id>.sh          # файл-профиль: переменные GENCTL_*
core/tpl/python/watch.py  # TUI-панель watch
.data/                    # состояние машины (gitignored): models/, output/,
                          # logs/, canon .env активного профиля
```

## 4. Профиль

Файл `profiles/<id>.sh` с переменными (без позиционных полей):

| Переменная | Смысл |
|---|---|
| `GENCTL_PROFILE_ID` / `GENCTL_PROFILE_DESC` | id и описание |
| `GENCTL_MODEL_GB` | размер скачки (прогноз pull) |
| `GENCTL_RAM_GATE_GIB` | RAM-гейт: старт разрешён только при свободной RAM ≥ порога |
| `GENCTL_DOWNLOAD_ARGS` | аргументы `scripts/download.py` внутри контейнера |
| `GENCTL_SERVE_ARGS` | serve-аргументы thenoise; `@MODELS@` → маунт-точка `/models` |
| `GENCTL_MEDIUM` | медиум: `image` (gen/edit), `mesh` (`genctl mesh`) или `video` (`genctl video`); дефолт `image`, валидируется `profile_load` |
| `GENCTL_VIDEO_STEPS` / `GENCTL_VIDEO_GUIDANCE` | рецепт клипа, который `genctl video` шлёт по умолчанию (пользовательский `--steps/--guidance` перекрывает). Только video-профили: дистиллятам нужен turbo-рецепт — движковый дефолт всегда base-рецепт и на турбо «закисает» (EXP-V1) |
| `GENCTL_SMOKE_FRAMES/STEPS/GUIDANCE/SIZE/TIMEOUT` | параметры смоука media-профилей (видео: минимум лестницы кадра; TIMEOUT 900 — первый клип = компиляция) |

### Профили

| id | модель | скачка | RAM-гейт | примечание |
|---|---|---|---|---|
| `anima` | Anima Turbo | ~6 GB | 10 GiB | маленькая и быстрая |
| `qwen21-int8` | Qwen-Image-2.1 Turbo INT8-ConvRot | ~16 GB | 22 GiB | gen+edit, KV-cache авто |
| `fibo2-int8` | Fibo 2.0 edit-turbo INT8 (Bria) | ~14 GB | 19 GiB | gen+edit, Edit Elo 1087 > qwen21 |
| `krea2-int8` | Krea 2 Turbo INT8 | ~20 GB | 25 GiB | quality anchor, без edit |
| `mageflow-int8` | Mage-Flow Turbo INT8 | ~18 GB | 23 GiB | 4 шага, максимальная скорость |
| `flux3-int8` | Flux.3 Image Klein INT8 (gated) | ~11 GB | 15 GiB | gen+edit; HF-токен + принятая лицензия; скачивание через core/tpl/hf-fetch.py |
| `hunyuan3d21` | Hunyuan3D 2.1 shape | ~7 GB | 12 GiB | mesh: картинка → .glb/.obj/.stl, только геометрия; gen/edit на нём отказывают с рецептом, работает `genctl mesh` |
| `wan22` | Wan 2.2 TI2V-5B FastWan turbo int8 | ~13 GB | 18 GiB | video: T2V/I2V, 4 шага, 1280×704, без звука; `genctl video` |
| `wan22-14b` | Wan 2.2 T2V-A14B 4-step int8 (два эксперта) | ~34 GB | 40 GiB | video: T2V, качество; оба эксперта резидентно на 59.5 GiB |
| `ltx25` | LTX 2.5 22B distilled int8 | ~37 GB | 42 GiB | video: T2V/I2V/FLF2V, синхронный звук в mp4; `--end-image` |

Точные чекпойнт-пути — из `docs/models/*.md` и `scripts/download.py`;
живые факты путей — EXP-001/003.

### HF-токен (опционально)

Файл `$DATA_DIR/hf-token` (chmod 600, вне гита): если есть, download-контейнер
получает его маунтом на `/root/.cache/huggingface/token` — ускоряет HF и
открывает gated-репозитории (flux3). Профиль с `GENCTL_HF_GATED=1` требует
токен: при отсутствии `start`/`pull` спрашивают его скрытым вводом (TTY) и
сохраняют в этот файл, а без TTY (скрипты/CI) отказывают с рецептом
(read-токен hf.co + принятая лицензия модели + ручная запись файла). Задать
или обновить токен можно и явно: `--hf-token T` у `start`/`pull` (обе формы —
`--hf-token T` и `--hf-token=T`; значение пишется в тот же файл; попадает в
argv/историю шелла — ок для однопользовательской машины, для скрытого ввода —
`rm` файла и повтор). При падении скачивания gated-профиля die предлагает
именно обновление токена (типичный случай — протухший токен или непринятая
лицензия).

## 5. Контейнер

- Образ: `ghcr.io/lemonade-sdk/thenoise:<пин>-gfx1151` (v0.17.0 на момент
  спеки; существование тега проверить `podman manifest inspect` при приёмке).
- Рантайм — **podman** (на evo 5.7.0 rootless, канон машины); compose не
  используется — односервисный стек = один `podman run`.
- Аргументы: `--device /dev/kfd --device /dev/dri`, группа по ранタイму:
  rootless podman → `--group-add keep-groups` (числовой gid в userns не
  мапится на host-группу узла — факт EXP-001), rootful → `--group-add <gid
  render>`, `--security-opt seccomp=unconfined`, `--ipc=host`.
- Маунты: `.data/models → /models` (rw — контейнер сам качает веса через
  download.py), named volume `genctl-cache → /cache` (job-артефакты),
  `.data/output → /output`.
- Сеть: `-p 8090:8000`, bind **0.0.0.0** (LAN: API и web-UI). Имя
  контейнера `genctl-<профиль>`.
- Web-UI встроен в thenoise (корень `/`); genctl не строит свой UI —
  `genctl ui` печатает `http://<host>:8090/`.

## 6. Команды (контракты)

| Команда | Поведение | Ошибки (код 1) |
|---|---|---|
| `start <профиль> [--port N] [--bind A] [--no-autostart] [--yes]` | preflight → RAM-гейт → pull недостающих весов (прогресс HF в лог) → контейнер → wait `/health` → smoke → юниты+watchdog+linger (если не было явного stop) → запись канона `.env` | неизвестный профиль; RAM-гейт с рецептом «освободи память» (что остановить — решение пользователя); порт занят |
| `stop` | честный стоп (podman stop, юниты вниз, stop-маркер) | не запущен → «не запущено», rc 0 |
| `status [--json]` | жив? профиль? модель/умения из `/health`, очередь `/jobs` | |
| `pull <профиль> [--hf-token T]` | prefetch весов без старта (контейнер download.py); `--hf-token` перезаписывает сохранённый токен | gated-профиль: 401/403 при скачивании → die с рецептом обновления токена |
| `logs [-f] [-n N]` | podman logs контейнера | |
| `watch [--interval N]` | TUI-дашборд (терминал) / plain-стрим (пайп) | |
| `gen "prompt" [--profile P] [--out F] [--steps N] [--seed N] [--size WxH]` | одна картинка **через живой сервер** и его ОЧЕРЕДЬ `/jobs/text2image` (прогресс в watch, resolved-seed в ответе; сервер не поднимает) | нет живого сервера → отказ с рецептом «genctl start <профиль>» (подъём = минуты компиляции, только явно); активный профиль не image-медиум → отказ с рецептом «genctl mesh» / «stop && start» |
| `edit <картинка> "инструкция" [--profile P] [--out F] [--steps N] [--seed N]` | редактирование через `/jobs/edit` (image = base64, размер вывода задаёт первая картинка); только edit-модели | не-PNG/нет файла; профиль не edit-модель; активный профиль не image-медиум → отказ с рецептом; сервер не жив |
| `mesh <картинка> [--out F] [--steps N] [--seed N] [--format glb\|obj\|stl]` | картинка → 3D-меш через живой mesh-сервер, очередь `/jobs/mesh` (тело через stdin — факт EXP-001; формат по умолчанию glb); сервер не поднимает | нет канона / активный профиль не mesh-медиум → «genctl start hunyuan3d21»; нет файла; сервер не жив; `--format` ≠ glb\|obj\|stl |
| `video "промпт" [--image F] [--end-image F] [--out F] [--frames N] [--fps N] [--steps N] [--guidance F] [--seed N] [--size WxH] [--format mp4\|webm]` | клип через живой видео-сервер, очередь `/jobs/video` (тело через stdin — EXP-001; `--image` = первый кадр I2V, `--end-image` = FLF2V у ltx25; кадры сервер округляет до лестницы кодека; turbo-рецепт шагов/CFG едет из профиля автоматически); сервер не поднимает | нет канона / активный профиль не video-медиум → «genctl start wan22»; нет файла; сервер не жив; `--format` ≠ mp4\|webm |
| `ui` | URL web-UI | сервер не жив |
| `doctor` | GPU (`/dev/kfd`,`/dev/dri`), группы, podman, диск, свободная RAM, образ, веса профилей | |
| `uninstall [--purge-models] [--purge-image] [--yes]` | снять привязки: юниты, контейнер, volume, маркеры; клон/`.data` не трогаются | |

Смена профиля = `genctl stop && genctl start <другой>` (thenoise грузит одну
модель за раз; автомат «stop старого внутри start» не делаем — явность).

## 7. Жизненный цикл и автозапуск

- Юниты пользователя systemd: `genctl.service` (+ `-watchdog.timer` 1 мин)
  и linger — паттерн llmctl 1:1. Watchdog перезапускает упавший контейнер.
- **Явный `genctl stop`** кладёт stop-маркер: watchdog молчит, после ребута
  evo автостарта нет. `genctl start` маркер снимает.
- Health: поллинг `GET /health` (200 = готов; загрузка модели может занимать
  минуты — потолок ожидания 20 мин с прогресс-строкой, дальше FAIL с
  диагностикой из логов). Схема — факт EXP-001: `models[]` +
  `capabilities.image.i2i` (edit), не `model`/`editing`.
- Smoke после health: одна маленькая генерация (512×512, минимум steps) через
  API; «SMOKE: OK» = юниты включаются. Mesh-медиум — иначе: POST `/mesh`
  (sync) с репозиторной картинкой `core/tpl/smoke_mesh.png`, 4 шага, ответ
  `.glb` — проверка магии «glTF». Видео: POST `/video` (sync), T2V без
  картинки, минимум лестницы кодека и released-шаги — профильные
  `GENCTL_SMOKE_FRAMES/STEPS/SIZE` (+`GENCTL_SMOKE_TIMEOUT=900`: первый клип
  = компиляция), ответ mp4 — магия «ftyp».

## 8. Дашборд `genctl watch`

python3-stdlib TUI (каркас по образцу llmctl watch: TUI в терминале,
plain-стрим в пайпе, `--selfcheck` для батареи). Блоки те же, что у
сестринского пульта: шапка (`genctl watch | хост · порт · профиль`,
интервал, логи live/пауза p, выход q) · «Движок» + «Железо» (двухколоночный
верх) · «Метрики» · «Скорость» (спарклайны) · «Логи» (`podman logs -f`,
вертикальный клип, WARN/Error окрашены). Отличие — ТОЛЬКО содержимое
«Метрик»: диффузия вместо токенов. «Никогда не „?"» — отсутствующий
источник/поле → «—».

| Блок | Содержимое | Источник |
|---|---|---|
| Движок | Аптайм, Состояние, Модель, Edit (да/нет), Веса диск, Кэш (compile-volume) | `/health`, podman, du |
| Железо | CPU temp (k10temp), GPU temp/freq/load/power (amdgpu sysfs), VRAM, GTT, RAM (бар used/total) | `watch_hw.py` (faux-seam `GENCTL_SYSFS_*`) |
| Метрики | Генерация (средн·посл сек/карт), Шаг (средн·посл с/шаг), Прогресс (step/of · stage), Очередь, Сгенерировано (сессия: карт · i2i по `resolved.mode`), Разрешение | `/jobs`, тайминги job'ов |
| Скорость | спарклайны сек/картинку: gen: / edit: / видео: | тайминги по режимам |
| Логи | хвост контейнера live | podman logs -f |

Температуры: ≥80 °C жёлтым, ≥90 °C красным; RAM ≥80/90 % — жёлтый/красный.
Тёплое среднее: первый после старта сервера прогон (torch.compile) в среднее
не идёт. Завершившиеся между рестартами панели — «—» (честно, без выдумки).
Рестарт панели: «Генерация»/«Сгенерировано»/«Разрешение» восстанавливаются
bootstrap'ом из истории `/jobs` (started/completed), «Шаг» — нет (сервер не
отдаёт тайминги шагов) — честное «—» до живого job'а. `/health` опрашивается
раз в HEALTH_EVERY тиков (и сразу при пропаже `/jobs`) — опрос каждым тиком
замусоривает access-лог; access-строки GET /health и GET /jobs фильтруются из
панели «Логи» (в файле логов всё остаётся). Шкала «Скорости» — окно 32 задач
(глиф = задача, добивка «·», дальше скольжение). Кадр печатается без
хвостового `\n` и с `\033[J` — печать последней строки полного кадра иначе
двигает экран и рвёт нижнюю рамку.
Живой ход задачи: только строка «Прогресс» (бар из `/jobs`, тик 1-2 с).
tqdm-бар в podman-логе НЕ живой: conmon буферизует частичные строки и отдаёт
их одним куском на `\n` — факт замера 2026-11-27 (20 с сэмплинга, все
фрагменты пришли в момент завершения), поэтому в «Логах» бар появляется
только по завершении задачи.

Метрики скорости: **сек/картинка** (главная), **steps/sec** (чистая скорость
denoise), **сек/мегапиксель** (нормировка на разрешение: честное сравнение
моделей/размеров; MP = W×H/1e6). Холодные запуски (torch.compile при первом
после старта контейнера) в средние не подмешиваются — помечаются отдельно.

- watch (plain) + smoke при старте; первый EXP-прогон: PASS оба профиля —
  факты и метрики в `exp/EXP-001-evo-acceptance.md` (anima 4.8 с/1024×768,
  qwen21-int8 20.2 с; RAM-факты; 10 починенных по живым фактам дефектов).

## 9. Тесты и приёмка

- Внутренние: bats, faux-подставки (podman/curl/systemctl/id/flock) по
  паттерну llmctl; изоляция реального podman из PATH; shellcheck/shfmt
  гейтом. Суиты плоско `tests/NN_<имя>.bats`.
- EXP-приёмка на evo (по GO пользователя, из GitHub-клона): preflight на
  голой машине → `start anima` → smoke → `gen` → `watch` (plain) → stop →
  автостарт-матрица (ребут/маркер) → `start qwen21-int8` → smoke.
  Результаты — `.dev/external`-аналог в клоне genctl (`*.result.txt`).

## 10. Границы v1 (не делаем)

- Видео/mesh/controlmap/upscale-команды — не в v1 (движок их умеет; CLI-флаги
  профилей можно добавить позже без смены архитектуры).
- Локальный (не-контейнерный) запуск thenoise, docker-рантайм, несколько
  одновременных профилей, собственный web-UI, LoRA-менеджмент, docker.

## 11. Риски

- Реальный entrypoint/лейаут образа может расходиться с доками (live-прогон
  не проверялся — в контейнере нет gfx1151); вскрывается на EXP-приёмке,
  чинится в `container.sh`.
- Скорость pull через HF в контейнере (16 GB) — прогресс из stdout
  download.py парсить минимально (строки-проценты), не гарантировать формат.
- Watchdog+linger на evo уже заняты llmctl-юнитами (`gufo-compose.service`,
  `lctl`) — имена юнитов genctl обязаны быть distinct (продукты живут на
  одной машине, не пересекаясь); linger уже включён (не трогаем, только
  проверяем). RAM-гейт — единственный механизм, защищающий от совместного
  запуска двух стеков; прогноз потребления genctl в гейте консервативен
  (веса + запас на декод/compile).
