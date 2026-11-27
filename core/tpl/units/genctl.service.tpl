[Unit]
Description=genctl: TheNoise container (__PROFILE__)
[Service]
Type=oneshot
ExecStart=/usr/bin/podman start __CONTAINER__
RemainAfterExit=yes
ExecStop=/usr/bin/podman stop -t 60 __CONTAINER__
