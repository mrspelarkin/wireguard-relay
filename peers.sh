#!/bin/bash

set -euo pipefail
export LC_ALL=C
umask 077

state=${RELAY_STATE_DIR:-/var/lib/wireguard-relay}
endpoint_file=${RELAY_ENDPOINT_FILE:-/etc/wireguard/relay.endpoint}

die() { printf '%s\n' "$*" >&2; exit 1; }

valid_endpoint() {
    [[ $1 =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3}):([0-9]{1,5})$ ]] || return 1
    local octet
    for octet in "${BASH_REMATCH[@]:1:4}"; do (( 10#$octet <= 255 )) || return 1; done
    (( 10#${BASH_REMATCH[5]} > 0 && 10#${BASH_REMATCH[5]} <= 65535 ))
}

provision() {
    local endpoint=$1 target=$2 entry_private entry_public exit_private exit_public
    valid_endpoint "$endpoint" || die 'Неправильный IPv4-адрес или порт'
    entry_private=$(wg genkey)
    exit_private=$(wg genkey)
    entry_public=$(wg pubkey <<< "$entry_private")
    exit_public=$(wg pubkey <<< "$exit_private")
    mkdir -- "$target" || die 'Выберите новую директорию'
    printf '%s\n' "$endpoint" > "$target/relay.endpoint"
    cat > "$target/entry.conf" <<EOF
[Interface]
Address = 10.0.0.1/24
ListenPort = ${endpoint##*:}
PrivateKey = $entry_private
Table = off
PostUp = /usr/local/lib/wireguard-relay/network.sh entry up %i
PostDown = /usr/local/lib/wireguard-relay/network.sh entry down %i

[Peer]
PublicKey = $exit_public
AllowedIPs = 0.0.0.0/0
EOF
    cat > "$target/exit.conf" <<EOF
[Interface]
Address = 10.0.0.100/32
PrivateKey = $exit_private
PostUp = /usr/local/lib/wireguard-relay/network.sh exit up %i
PostDown = /usr/local/lib/wireguard-relay/network.sh exit down %i

[Peer]
PublicKey = $entry_public
Endpoint = $endpoint
AllowedIPs = 10.0.0.1/32, 10.0.0.128/25
PersistentKeepalive = 25
EOF
}

read_peer() { IFS=' ' read -r address public private status < "$1"; }
apply_peer() { wg set wg0 peer "$public" allowed-ips "$address/32"; }

save_peer() {
    local temp
    temp=$(mktemp "$state/peer.XXXXXXXX")
    if ! printf '%s %s %s %s\n' "$address" "$public" "$private" "$status" > "$temp" ||
        ! mv -fT -- "$temp" "$state/peers/$name"; then
        rm -f -- "$temp"
        return 1
    fi
}

enable_peer() {
    [[ $status == disabled ]] || return 0
    apply_peer
    status=enabled
    if ! save_peer; then
        wg set wg0 peer "$public" remove
        return 1
    fi
}

disable_peer() {
    [[ $status == enabled ]] || return 0
    wg set wg0 peer "$public" remove
    status=disabled
    if ! save_peer; then
        apply_peer
        return 1
    fi
}

create_peer() {
    local candidate file used configured
    [[ ! -e $state/peers/$name ]] || die 'Это имя уже используется'
    configured=$(wg show wg0 allowed-ips)
    for candidate in {129..254}; do
        used=0
        for file in "$state"/peers/*; do
            read_peer "$file"
            if [[ $address == 10.0.0."$candidate" ]]; then used=1; break; fi
        done
        address=10.0.0.$candidate
        if (( ! used )) && ! grep -Fqw "$address/32" <<< "$configured"; then break; fi
        address=
    done
    [[ -n $address ]] || die 'Нет свободных адресов для клиентов'
    private=$(wg genkey)
    public=$(wg pubkey <<< "$private")
    status=disabled
    save_peer
    enable_peer
}

export_peer() {
    local endpoint server_public
    IFS= read -r endpoint < "$endpoint_file"
    valid_endpoint "$endpoint" || die 'Неверный адрес или порт в файле relay.endpoint'
    server_public=$(wg show wg0 public-key)
    cat <<EOF
[Interface]
Address = $address/32
PrivateKey = $private
DNS = 1.1.1.1

[Peer]
PublicKey = $server_public
Endpoint = $endpoint
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF
}

command=${1:-}
case "$command" in
    init)
        (( $# == 3 )) || die 'Использование: peers.sh init IPv4:порт {Свободная директория}'
        provision "$2" "$3"
        exit
        ;;
    password)
        (( $# == 1 )) || die 'Использование: peers.sh password'
        password=$(openssl rand -hex 32)
        install -d -m 700 -- "$state"
        printf '%s' "admin:$password" | sha256sum > "$state/password.sha256"
        printf '%s\n' "$password"
        exit
        ;;
esac

mkdir -p -m 700 -- "$state/peers"
exec 9>"$state/lock"
flock -w 5 9 || die 'Иная операция уже запущена'
shopt -s nullglob

case "$command" in
    list|restore)
        for file in "$state"/peers/*; do
            read_peer "$file"
            if [[ $command == list ]]; then
                printf '%s\t%s\t%s\n' "${file##*/}" "$address" "$status"
            elif [[ $status == enabled ]]; then
                apply_peer
            fi
        done
        ;;
    create|enable|disable|delete|export)
        name=${2:-}
    [[ $name =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,31}$ ]] || die 'Недопустимое имя клиента'
        if [[ $command == create ]]; then
            create_peer
            exit
        fi
        [[ -f $state/peers/$name ]] || die 'Клиент не найден'
        read_peer "$state/peers/$name"
        case "$command" in
            enable) enable_peer ;;
            disable) disable_peer ;;
            delete) disable_peer; rm -- "$state/peers/$name" ;;
            export) export_peer ;;
        esac
        ;;
    *) die 'Использование: peers.sh {init|password|list|create|enable|disable|delete|export|restore}' ;;
esac
