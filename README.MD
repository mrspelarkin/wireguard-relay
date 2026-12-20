# WireGuard Relay

Панель управления клиентами двухсерверного каскада WireGuard. Каждый клиент изолирован и имеет собственный профиль.

## Развёртывание

На обеих VPS с Debian или Ubuntu установите `wireguard-tools`, `iproute2` и `iptables`. На входной также нужны `socat` и `openssl`.

Сгенерируйте пару конфигураций на доверенной машине:

```bash
bash peers.sh init {Адрес входного сервера}:51820 ./private
```

Файл `entry.conf` относится к входной VPS, `exit.conf` — к выходной. Оба содержат приватные ключи. Файлы рассчитаны на отдельную установку с интерфейсом `wg0` и свободной таблицей маршрутизации 200.

На обеих VPS установите сетевой скрипт из репозитория:

```bash
sudo install -d /usr/local/lib/wireguard-relay /etc/wireguard
sudo install -m 755 network.sh /usr/local/lib/wireguard-relay/
```

На **входной VPS** из каталога, куда передали конфиги и файлы проекта:

```bash
sudo install -m 600 entry.conf /etc/wireguard/wg0.conf
sudo install -m 600 relay.endpoint /etc/wireguard/relay.endpoint
sudo install -m 755 peers.sh panel.sh /usr/local/lib/wireguard-relay/
sudo install -m 644 wireguard-relay-panel.service /etc/systemd/system/
sudo /usr/local/lib/wireguard-relay/peers.sh password
sudo systemctl daemon-reload
sudo systemctl enable --now wg-quick@wg0 wireguard-relay-panel
```

В выводе ожидается пароль от admin.
Также на входной VPS требуется открыть порт 51820/UDP для входящих соединений.

На **выходной VPS**:

```bash
sudo install -m 600 exit.conf /etc/wireguard/wg0.conf
sudo systemctl enable --now wg-quick@wg0
```

## Панель

Адрес панели - http://localhost:8080

Для доступа к панели управления, можно использовать SSH:

```bash
ssh -N -L 127.0.0.1:8080:127.0.0.1:8080 root@{Адрес входного сервера}
```

Панель привязана к интерфейсу lo и принимает IPv4-соединения из 127.0.0.0/8.
