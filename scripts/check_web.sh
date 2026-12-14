#!/usr/bin/env bash
set -u

URLS=(
    "http://web-apache.asir.lan/"
    "https://web1.asir.lan/"
    "https://web2.asir.lan/"
    "https://intranet.asir.lan/"
    "https://www.asir.lan/"
    "http://web-apache.asir.lan:8080/"
)

if [ "$#" -gt 0 ]; then
    URLS=("$@")
fi

FAIL=0
TS=$(date '+%Y-%m-%d %H:%M:%S')

for url in "${URLS[@]}"; do
    read -r code ttotal <<< "$(curl -s -o /dev/null -m 5 -w '%{http_code} %{time_total}' "$url" || echo '000 0.000000')"
    if [ "$code" -ge 200 ] && [ "$code" -lt 400 ]; then
        printf '[%s] OK   %s -> HTTP %s time_total=%ss\n' "$TS" "$url" "$code" "$ttotal"
    else
        printf '[%s] FAIL %s -> HTTP %s time_total=%ss\n' "$TS" "$url" "$code" "$ttotal"
        FAIL=1
    fi
done

exit "$FAIL"
