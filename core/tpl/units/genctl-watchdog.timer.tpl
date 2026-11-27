[Unit]
Description=genctl watchdog timer (1 min)
[Timer]
OnBootSec=2min
OnUnitActiveSec=1min
Unit=genctl-watchdog.service
[Install]
WantedBy=timers.target
