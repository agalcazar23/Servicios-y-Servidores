#!/bin/bash
for i in $(seq 1 20); do
  if ip link show tun0 >/dev/null 2>&1; then break; fi
  sleep 0.5
done
ip link set tun0 up
ip addr replace 192.168.10.50/24 dev tun0
ip addr replace 10.99.0.50/24 dev tun0
ip route replace 192.168.10.0/24 dev tun0 src 192.168.10.50
