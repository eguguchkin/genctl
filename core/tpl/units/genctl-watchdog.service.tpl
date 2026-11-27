[Unit]
Description=genctl watchdog: restart TheNoise unless explicitly stopped
[Service]
Type=oneshot
ExecStart=__GENCTL__ _watchdog
