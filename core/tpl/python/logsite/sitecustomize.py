# Purpose: маунтится в serve-контейнер на PYTHONPATH — python импортирует
#   sitecustomize автоматически, и корневой уровень логов поднимается с
#   дефолтного WARNING (в serve-режиме thenoise его не ставит — «внутренняя
#   кухня» INFO: загрузка модели, job queued/started/completed — видна).
#   Уровень задаётся env GENCTL_LOG_LEVEL (ставит container_run_args).
#
# Limitations/assumptions: stdlib only; молча выходит при любом мусоре в
#   env — уровень логов не повод валить сервер.
import logging
import os

_level = os.environ.get("GENCTL_LOG_LEVEL", "").upper()
if _level in ("DEBUG", "INFO", "WARNING", "ERROR"):
    logging.basicConfig(level=getattr(logging, _level))
