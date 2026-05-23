#!/bin/bash

# Определяем директорию скрипта и загружаем конфиг
SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"
if [ -f "$SCRIPT_DIR/../config.env" ]; then
    source "$SCRIPT_DIR/../config.env"
else
    echo "Ошибка: config.env не найден!" && exit 1
fi

TABLE="$TABLE_NAME"
SET="$SET_NAME"
URL="$LIST_URL"

CACHE_DIR="/var/cache/vpn-sync"
CACHE_RAW="$CACHE_DIR/last_raw.txt"
CACHE_NFT="$CACHE_DIR/last_working.nft"
BACKUP_NFT="${CACHE_NFT}.bak"
LOCAL_LIST="/etc/vpn-sync/local_sites.list"

mkdir -p "$CACHE_DIR"
mkdir -p "$(dirname "$LOCAL_LIST")"
touch "$LOCAL_LIST"

log_message() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1"
    logger -t vpn-sync "$1"
}

rollback() {
    if [ -f "$BACKUP_NFT" ]; then
        log_message "Выполняю откат сета..."
        if nft -f "$BACKUP_NFT"; then
            cp "$BACKUP_NFT" "$CACHE_NFT"
            conntrack -F >/dev/null 2>&1
            exit 0
        else
            exit 1
        fi
    fi
}

case "$1" in
    --rollback) rollback ;;
esac

TMP_NEW="/tmp/vpn_new.txt"
TMP_NFT="/tmp/vpn_new.nft"

log_message "Проверка обновлений списка..."

if curl -s -L --connect-timeout 20 "$URL" -o "$TMP_NEW"; then
    if [ -f "$CACHE_RAW" ]; then
        if [ "$(md5sum "$CACHE_RAW" | awk '{print $1}')" == "$(md5sum "$TMP_NEW" | awk '{print $1}')" ]; then
            log_message "Изменений не обнаружено."
            BASE_LIST="$CACHE_RAW"
            rm -f "$TMP_NEW"
        else
            log_message "Список изменился. Обновляю кэш."
            [ -f "$CACHE_NFT" ] && cp "$CACHE_NFT" "$BACKUP_NFT"
            mv "$TMP_NEW" "$CACHE_RAW"
            BASE_LIST="$CACHE_RAW"
        fi
    else
        mv "$TMP_NEW" "$CACHE_RAW"
        BASE_LIST="$CACHE_RAW"
    fi
else
    if [ -f "$CACHE_RAW" ]; then
        BASE_LIST="$CACHE_RAW"
    else
        exit 1
    fi
fi

grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?' "$BASE_LIST" > "${TMP_NEW}.clean"

if [ -s "$LOCAL_LIST" ]; then
    grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?' "$LOCAL_LIST" >> "${TMP_NEW}.clean"
fi

if nft list set ip "$TABLE" "$SET" >/dev/null 2>&1; then
    nft list set ip "$TABLE" "$SET" | grep -E -o '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+ expires' | awk '{print $1}' > "${TMP_NEW}.dnsmasq"
    if [ -s "${TMP_NEW}.dnsmasq" ]; then
        cat "${TMP_NEW}.dnsmasq" >> "${TMP_NEW}.clean"
    fi
    rm -f "${TMP_NEW}.dnsmasq"
fi

if ! aggregate6 "${TMP_NEW}.clean" > "${TMP_NEW}.collapsed"; then
    rm -f "${TMP_NEW}.clean" && exit 1
fi

{
    echo "flush set ip $TABLE $SET"
    if [ -s "${TMP_NEW}.collapsed" ]; then
        awk -v tbl="$TABLE" -v st="$SET" '{print "add element ip " tbl " " st " { " $1 " timeout 0s }"}' "${TMP_NEW}.collapsed"
    fi
} > "$TMP_NFT"

if nft -f "$TMP_NFT"; then
    log_message "УСПЕХ! Сет обновлен."
    cp "$TMP_NFT" "$CACHE_NFT"
    conntrack -F >/dev/null 2>&1
else
    rm -f "${TMP_NEW}.clean" "${TMP_NEW}.collapsed" "$TMP_NFT"
    rollback
fi

rm -f "${TMP_NEW}.clean" "${TMP_NEW}.collapsed" "$TMP_NFT"

