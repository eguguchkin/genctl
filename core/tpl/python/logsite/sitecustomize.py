# Purpose: mounted into the serve container on PYTHONPATH — python imports
#   sitecustomize automatically, and the root log level is raised from the
#   WARNING default (thenoise does not set it in serve mode — the "internal
#   kitchen" INFO: model load, job queued/started/completed — stays
#   visible). The level comes from the GENCTL_LOG_LEVEL env (set by
#   container_run_args).
#
# Limitations/assumptions: stdlib only; exits silently on any garbage in
#   the env — a log level is no reason to crash the server.
import logging
import os

_level = os.environ.get("GENCTL_LOG_LEVEL", "").upper()
if _level in ("DEBUG", "INFO", "WARNING", "ERROR"):
    logging.basicConfig(level=getattr(logging, _level))
