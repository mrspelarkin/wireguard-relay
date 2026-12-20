#!/bin/bash

set -euo pipefail

role=$1
action=$2
iface=$3
pool=10.0.0.128/25
state=/var/lib/wireguard-relay
base=/usr/local/lib/wireguard-relay

if [[ $role == entry ]]; then
    chain=WR_ENTRY
else
    chain=WR_EXIT
fi

ipt() { iptables -w 5 "$@"; }
remove_rule() {
    local table=$1 chain_name=$2
    shift 2
    if ipt -t "$table" -C "$chain_name" "$@" 2>/dev/null; then
        ipt -t "$table" -D "$chain_name" "$@"
    fi
}

down() {
    remove_rule filter INPUT -i "$iface" -s "$pool" -j DROP
    remove_rule filter FORWARD -i "$iface" -j "$chain"
    remove_rule filter FORWARD -o "$iface" -j "$chain"
    if ipt -S "$chain" >/dev/null 2>&1; then
        ipt -F "$chain"
        ipt -X "$chain"
    fi
    if [[ $role == entry ]]; then
        ip -4 rule del pref 2000 from "$pool" iif "$iface" lookup 200 2>/dev/null || true
    elif [[ -r $state/exit-wan ]]; then
        read -r wan < "$state/exit-wan"
        remove_rule nat POSTROUTING -s "$pool" -o "$wan" -j MASQUERADE
        rm -- "$state/exit-wan"
    fi
}

if [[ $action == down ]]; then
    down
    exit
fi
[[ $action == up ]]

ipt -N "$chain"
trap down EXIT
sysctl -qw net.ipv4.ip_forward=1

if [[ $role == entry ]]; then
    sysctl -qw "net.ipv4.conf.$iface.rp_filter=2"
    read -r endpoint < /etc/wireguard/relay.endpoint
    ipt -A "$chain" -i "$iface" -o "$iface" -d "$pool" \
        -m conntrack --ctstate ESTABLISHED,RELATED --ctdir REPLY -j ACCEPT
    for destination in 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 \
        169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 224.0.0.0/4 240.0.0.0/4 "${endpoint%:*}/32"; do
        ipt -A "$chain" -i "$iface" -s "$pool" -d "$destination" -j DROP
    done
    ipt -A "$chain" -i "$iface" -o "$iface" -s "$pool" -j ACCEPT
    ip -4 route add default dev "$iface" table 200
    ip -4 rule add pref 2000 from "$pool" iif "$iface" lookup 200
    bash "$base/peers.sh" restore
else
    wan=$(ip -4 route get 1.1.1.1 | awk 'NR == 1 {for (i=1; i<NF; i++) if ($i=="dev") {print $(i+1); exit}}')
    [[ -n $wan && $wan != "$iface" ]]
    install -d -m 700 -- "$state"
    printf '%s\n' "$wan" > "$state/exit-wan"
    ipt -A "$chain" -i "$iface" -o "$wan" -s "$pool" -j ACCEPT
    ipt -A "$chain" -i "$wan" -o "$iface" -d "$pool" \
        -m conntrack --ctstate ESTABLISHED,RELATED --ctdir REPLY -j ACCEPT
    ipt -t nat -A POSTROUTING -s "$pool" -o "$wan" -j MASQUERADE
fi

ipt -A "$chain" -j DROP
ipt -I INPUT 1 -i "$iface" -s "$pool" -j DROP
ipt -I FORWARD 1 -i "$iface" -j "$chain"
ipt -I FORWARD 1 -o "$iface" -j "$chain"
trap - EXIT
