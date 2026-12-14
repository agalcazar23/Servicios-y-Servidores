#!/bin/bash
ip addr replace 192.168.10.1/32 dev tun0
ip link set tun0 up
ip route replace 192.168.10.50/32 dev tun0
ip route replace 10.99.0.50/32 dev tun0
exec sleep infinity
