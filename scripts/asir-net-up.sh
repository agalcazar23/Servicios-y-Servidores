#!/bin/bash
ip link show dummy0 >/dev/null 2>&1 || ip link add dummy0 type dummy
ip link set dummy0 up
for ip in 192.168.10.1/32 192.168.10.10/32 192.168.10.20/32 192.168.10.21/32 192.168.10.25/32 192.168.10.30/32; do
  ip addr replace "$ip" dev dummy0
done
