#!/bin/bash
if [ "$EUID" -ne 0 ]; then
  echo "Пожалуйста, запустите от имени root" && exit 1
fi

# Загружаем конфигурацию
source ./config.env

echo "1. Установка необходимых пакетов..."
apt-get update && apt-get install -y nftables dnsmasq aggregate6 curl conntrack

echo "2. Копирование и генерация конфигурации фаервола..."
mkdir -p /etc/nftables
cat <<EOF > /etc/nftables.conf
#!/usr/sbin/nft -f

table ip $TABLE_NAME {}
delete table ip $TABLE_NAME

table ip $TABLE_NAME {
    set $SET_NAME {
        type ipv4_addr
        flags interval,timeout
        timeout 1d
    }

    chain prerouting {
        type filter hook prerouting priority mangle; policy accept;
        udp dport { 80, 443 } ip daddr @$SET_NAME drop
        ip daddr $LAN_NET return
        ip daddr @$SET_NAME meta mark set 1 counter
    }

    chain forward {
        type filter hook forward priority mangle; policy accept;
        oifname "$VPN_IF" tcp flags syn tcp option maxseg size set 1132 counter
    }

    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        oifname "$VPN_IF" masquerade
    }
}
EOF

echo "3. Настройка dnsmasq..."
cat <<EOF > /etc/dnsmasq.conf
user=root
group=root
domain-needed
bogus-priv
no-resolv
server=77.88.8.8
server=77.88.8.1
cache-size=1000
listen-address=127.0.0.1,$SERVER_IP
conf-dir=/etc/dnsmasq.d/,*.conf

interface=$LAN_IF
dhcp-range=$DHCP_RANGE
dhcp-option=3,$SERVER_IP
dhcp-option=6,$SERVER_IP
log-queries
log-dhcp
log-facility=/var/log/dnsmasq.log
bind-interfaces
dhcp-authoritative
no-negcache
filter-AAAA
EOF

# Копируем список доменов для генерации динамических сетов
mkdir -p /etc/dnsmasq.d
cat <<EOF > /etc/dnsmasq.d/services.conf
nftset=/://google.com
nftset=/://youtube.com
nftset=/://googlevideo.com
nftset=/://ytimg.com
nftset=/telegram.org/4#ip#$TABLE_NAME#$SET_NAME
nftset=/://github.com
EOF

echo "4. Установка скрипта vpn-sync в систему..."
cp ./scripts/vpn-sync.sh /usr/local/bin/vpn-sync
chmod +x /usr/local/bin/vpn-sync

echo "5. Создание таймера systemd..."
cat <<EOF > /etc/systemd/system/vpn-sync.service
[Unit]
Description=VPN Subnets Synchronization Service
After=network.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/vpn-sync
EOF

cat <<EOF > /etc/systemd/system/vpn-sync.timer
[Unit]
Description=Run VPN Sync every 12 hours

[Timer]
OnBootSec=5min
OnUnitActiveSec=12h
Unit=vpn-sync.service

[Install]
WantedBy=timers.target
EOF

echo "6. Включение и запуск служб..."
systemctl daemon-reload
systemctl enable --now nftables dnsmasq vpn-sync.timer

# Первый запуск для наполнения базы
/usr/local/bin/vpn-sync

echo "Установка завершена успешно!"

