#!/bin/bash
exec ssh -i /root/.ssh/id_ed25519 -o StrictHostKeyChecking=no -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ExitOnForwardFailure=yes -w 0:0 root@172.31.22.8 true
