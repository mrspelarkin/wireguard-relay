#!/bin/bash

set -euo pipefail
export LC_ALL=C

state=${RELAY_STATE_DIR:-/var/lib/wireguard-relay}
peers="$(dirname -- "$0")/peers.sh"

valid_host() {
    local octet
    [[ $1 == localhost:8080 ]] && return 0
    [[ $1 =~ ^127\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2}):8080$ ]] || return 1
    for octet in "${BASH_REMATCH[@]:1}"; do
        (( octet <= 255 )) || return 1
    done
    return 0
}

respond() {
    local status=$1 body=$2 type=${3:-text/plain} header=${4:-}
    printf 'HTTP/1.1 %s\r\nConnection: close\r\n' "$status"
    printf 'Content-Type: %s; charset=UTF-8\r\nContent-Length: %s\r\n' "$type" "${#body}"
    printf 'Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n'
    printf "Content-Security-Policy: default-src 'none'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'\r\n"
    [[ -z $header ]] || printf '%s\r\n' "$header"
    printf '\r\n%s' "$body"
    exit
}

bad() { respond '400 Bad Request' 'Некорректный запрос'; }
unauthorized() { respond '401 Unauthorized' 'Войдите в систему' text/plain 'WWW-Authenticate: Basic realm="WireGuard Relay"'; }

IFS= read -r -t 3 -n 2048 line || exit
[[ $line == *$'\r' && ${#line} -lt 2048 ]] || bad
read -r method path version extra <<< "${line%$'\r'}"
[[ $version == HTTP/1.1 && -z $extra ]] || bad

declare -A headers=()
for ((index=0; index<48; index++)); do
    IFS= read -r -t 2 -n 4096 line || bad
    [[ $line == *$'\r' && ${#line} -lt 4096 ]] || bad
    line=${line%$'\r'}
    [[ -n $line ]] || break
    [[ $line =~ ^([A-Za-z0-9-]+):[[:blank:]]*(.*)$ ]] || bad
    field=${BASH_REMATCH[1],,}
    [[ ! -v headers[$field] ]] || bad
    headers[$field]=${BASH_REMATCH[2]}
done
[[ -z $line && ! -v headers[transfer-encoding] ]] || bad
host=${headers[host]:-}
host=${host,,}
valid_host "$host" || bad

auth=${headers[authorization]:-}
[[ $auth =~ ^[Bb][Aa][Ss][Ii][Cc]\ ([A-Za-z0-9+/=]{1,128})$ ]] || unauthorized
credentials=$(printf '%s' "${BASH_REMATCH[1]}" | base64 -d 2>/dev/null) || unauthorized
[[ $credentials =~ ^admin:[a-f0-9]{64}$ ]] || unauthorized
IFS=' ' read -r expected _ < "$state/password.sha256" || respond '503 Service Unavailable' 'Сначала задайте пароль панели'
actual=$(printf '%s' "$credentials" | sha256sum)
[[ ${actual%% *} == "$expected" ]] || unauthorized

if [[ $method == GET && $path == / ]]; then
    listing=$(bash "$peers" list) || respond '503 Service Unavailable' 'Список клиентов недоступен'
    page='<!doctype html><html lang="ru"><meta charset="utf-8"><title>WireGuard Relay</title>
<h1>Профили WireGuard</h1>
<form action="/create" method="post"><label>Имя <input name="name" required
maxlength="32" pattern="[A-Za-z0-9][A-Za-z0-9_\-]{0,31}"></label>
<button>Создать</button></form>
<ul>'
    while IFS=$'\t' read -r name address status; do
        [[ -n $name ]] || continue
        if [[ $status == enabled ]]; then action=disable; label='Выключить'; status='включён'
        else action=enable; label='Включить'; status='выключен'; fi
        page+="<li><strong>$name</strong> $address ($status) <a href=\"/download/$name\">Скачать</a>
<form action=\"/$action\" method=\"post\"><button name=\"name\" value=\"$name\">$label</button></form>
<form action=\"/delete\" method=\"post\"><button name=\"name\" value=\"$name\">Удалить</button></form></li>"
    done <<< "$listing"
    respond '200 OK' "$page</ul></html>" text/html
fi

if [[ $method == GET && $path =~ ^/download/([A-Za-z0-9][A-Za-z0-9_-]{0,31})$ ]]; then
    name=${BASH_REMATCH[1]}
    config=$(bash "$peers" export "$name") || respond '404 Not Found' 'Профиль недоступен'
    respond '200 OK' "$config"$'\n' application/octet-stream "Content-Disposition: attachment; filename=\"$name.conf\""
fi

if [[ $method == POST && $path =~ ^/(create|enable|disable|delete)$ ]]; then
    action=${BASH_REMATCH[1]}
    [[ ${headers[origin]:-} == "http://$host" ]] || respond '403 Forbidden' 'Недопустимый источник запроса'
    length=${headers[content-length]:-}
    [[ ${headers[content-type]:-} == application/x-www-form-urlencoded &&
        $length =~ ^[1-9][0-9]?$ ]] || bad
    IFS= read -r -t 3 -N "$length" form || bad
    [[ $form =~ ^name=([A-Za-z0-9][A-Za-z0-9_-]{0,31})$ ]] || bad
    bash "$peers" "$action" "${BASH_REMATCH[1]}" || respond '409 Conflict' 'Не удалось выполнить операцию с профилем'
    respond '303 See Other' '' text/plain 'Location: /'
fi

respond '404 Not Found' 'Страница не найдена'
