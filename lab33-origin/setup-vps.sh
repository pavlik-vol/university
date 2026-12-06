#!/usr/bin/env bash
# Installs only the university lab API on the user's Debian 12 VPS.
set -Eeuo pipefail

if [[ $# -ne 1 || ! $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
  printf 'Usage: bash setup-vps.sh PUBLIC_IPV4\n' >&2
  exit 2
fi
readonly LAB33_IPV4="$1"
IFS=. read -r -a LAB33_OCTETS <<< "$LAB33_IPV4"
for LAB33_OCTET in "${LAB33_OCTETS[@]}"; do
  if (( 10#$LAB33_OCTET > 255 )); then
    printf 'Invalid IPv4 address.\n' >&2
    exit 2
  fi
done
readonly LAB33_ORIGIN='origin.pavlick.dpdns.org'
readonly LAB33_PROXY='api.pavlick.dpdns.org'
readonly LAB33_DIR='/opt/university-lab33'
readonly LAB33_CONTAINER='university-lab33-api'
readonly LAB33_CONF='/etc/nginx/sites-available/university-lab33.conf'
readonly LAB33_LINK='/etc/nginx/sites-enabled/university-lab33.conf'
readonly LAB33_ACME='/var/www/university-lab33-acme'
readonly LAB33_CERT='/etc/letsencrypt/live/university-lab33'
readonly LAB33_MARKER='# Managed by university lab 3.3'
readonly LAB33_SOURCE='https://raw.githubusercontent.com/pavlik-vol/university/41d12bcceaea5ec0e8b9dfc97e0fc1a55931c1db/lab33-origin/server.mjs'
readonly LAB33_SHA='2382775d32dd8b5fcd3ab833decb4e74a92835f45419980cfc8833918c616c38'
LAB33_TEMP=''
trap 'if [[ -n "$LAB33_TEMP" ]]; then rm -f -- "$LAB33_TEMP"; fi' EXIT
trap 'printf "\nОшибка на строке %s. Другие контейнеры и порт 443 не изменялись.\n" "$LINENO" >&2' ERR

fail() { printf '%s\n' "$*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || fail 'Запустите скрипт от root.'
. /etc/os-release
[[ ${ID:-} == debian && ${VERSION_ID:-} == 12 ]] || fail 'Этот скрипт подготовлен для Debian 12.'
command -v docker >/dev/null || fail 'Docker не найден. Ничего не установлено.'
docker info >/dev/null 2>&1 || fail 'Docker не отвечает. Его перезапуск не выполняется.'
command -v ss >/dev/null || fail 'Не найдена команда ss для проверки портов.'
# Record IDs only, never inspect VPN environment variables or credentials.
mapfile -t LAB33_EXISTING_IDS < <(docker ps --format '{{.ID}} {{.Names}}' | awk '$2 != "university-lab33-api" && $2 != "lab33-port-check" {print $1}')

for LAB33_HOST in "$LAB33_ORIGIN" "$LAB33_PROXY"; do
  if ! getent ahostsv4 "$LAB33_HOST" | awk '{print $1}' | grep -Fxq "$LAB33_IPV4"; then
    fail "DNS $LAB33_HOST пока не указывает на $LAB33_IPV4. Создайте A-запись DNS only (серое облако), дождитесь обновления и повторите запуск."
  fi
done

if [[ -e "$LAB33_CONF" ]] && ! head -n 1 "$LAB33_CONF" | grep -Fxq "$LAB33_MARKER"; then
  fail "Файл $LAB33_CONF уже существует и не помечен как файл лабораторной. Он не изменён."
fi
if [[ -e "$LAB33_LINK" || -L "$LAB33_LINK" ]]; then
  [[ -L "$LAB33_LINK" && $(readlink "$LAB33_LINK") == "$LAB33_CONF" ]] || fail "Путь $LAB33_LINK уже занят. Он не изменён."
fi
if docker container inspect "$LAB33_CONTAINER" >/dev/null 2>&1; then
  [[ $(docker inspect --format '{{ index .Config.Labels "university.lab" }}' "$LAB33_CONTAINER") == 3.3 ]] || fail "Имя контейнера $LAB33_CONTAINER уже занято. Контейнер не изменён."
  [[ $(docker inspect --format '{{.HostConfig.NetworkMode}}' "$LAB33_CONTAINER") == host ]] || fail 'Существующий контейнер API использует другой сетевой режим. Он не изменён.'
fi
for LAB33_PORT in 80 8443; do
  LAB33_LISTEN=$(ss -H -ltnp "sport = :$LAB33_PORT")
  if [[ -n "$LAB33_LISTEN" ]]; then
    if [[ $LAB33_PORT == 80 ]]; then
      [[ "$LAB33_LISTEN" == *'"nginx"'* ]] || fail "Порт 80 занят другой программой. Она не остановлена."
    else
      [[ -f "$LAB33_CONF" && "$LAB33_LISTEN" == *'"nginx"'* ]] || fail "Порт 8443 уже занят. Ничего не остановлено."
    fi
  fi
done
if [[ -n $(ss -H -ltn 'sport = :3100') ]] && ! docker container inspect "$LAB33_CONTAINER" >/dev/null 2>&1; then
  fail 'Порт 3100 уже занят. Ничего не остановлено.'
fi

printf '\nУстановка nginx, Certbot и curl. Docker и MTProto не перезапускаются.\n'
apt-get update
DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get install -y --no-install-recommends nginx certbot ca-certificates curl

install -d -m 755 "$LAB33_DIR" "$LAB33_ACME"
LAB33_TEMP=$(mktemp)
curl --fail --silent --show-error --location --connect-timeout 15 --max-time 60 "$LAB33_SOURCE" -o "$LAB33_TEMP"
printf '%s  %s\n' "$LAB33_SHA" "$LAB33_TEMP" | sha256sum --check --status || fail 'Контрольная сумма server.mjs не совпала. API не запускается.'
if [[ -e "$LAB33_DIR/server.mjs" ]] && ! printf '%s  %s\n' "$LAB33_SHA" "$LAB33_DIR/server.mjs" | sha256sum --check --status; then
  fail "В $LAB33_DIR/server.mjs другой код. Файл не перезаписан."
fi
install -m 644 "$LAB33_TEMP" "$LAB33_DIR/server.mjs"

if ! docker container inspect "$LAB33_CONTAINER" >/dev/null 2>&1; then
  docker run -d --name "$LAB33_CONTAINER" \
    --label university.lab=3.3 --restart unless-stopped \
    --memory 128m --pids-limit 64 --user node --read-only \
    --cap-drop ALL --security-opt no-new-privileges:true \
    --network host -e HOST=127.0.0.1 -e PORT=3100 -v "$LAB33_DIR:/app:ro" \
    node:22-alpine node /app/server.mjs
elif [[ $(docker inspect --format '{{.State.Running}}' "$LAB33_CONTAINER") != true ]]; then
  docker start "$LAB33_CONTAINER"
fi
LAB33_HEALTH_OK=0
for LAB33_TRY in 1 2 3 4 5; do
  if curl --fail --silent --show-error --max-time 3 http://127.0.0.1:3100/healthz; then LAB33_HEALTH_OK=1; break; fi
  sleep 1
done
[[ $LAB33_HEALTH_OK == 1 ]] || fail 'API не прошёл локальную проверку. Покажите docker logs university-lab33-api.'
printf '\n'

# First expose only the ACME challenge on HTTP; keep all existing vhosts.
if [[ ! -s "$LAB33_CERT/fullchain.pem" || ! -s "$LAB33_CERT/privkey.pem" ]]; then
  cat > "$LAB33_CONF" <<EOF
$LAB33_MARKER
server {
    listen 80;
    server_name $LAB33_ORIGIN $LAB33_PROXY;
    location ^~ /.well-known/acme-challenge/ { root $LAB33_ACME; }
    location / { return 404; }
}
EOF
  [[ -L "$LAB33_LINK" ]] || ln -s "$LAB33_CONF" "$LAB33_LINK"
  nginx -t
  systemctl is-active --quiet nginx || systemctl start nginx
  systemctl reload nginx
  printf '\nCertbot запросит email и согласие с условиями. Ответьте самостоятельно.\n'
  certbot certonly --webroot -w "$LAB33_ACME" \
    --cert-name university-lab33 -d "$LAB33_ORIGIN" -d "$LAB33_PROXY"
fi
[[ -s "$LAB33_CERT/fullchain.pem" && -s "$LAB33_CERT/privkey.pem" ]] || fail 'Сертификат не получен. HTTPS пока не включён.'

cat > "$LAB33_CONF" <<EOF
$LAB33_MARKER
server {
    listen 80;
    server_name $LAB33_ORIGIN $LAB33_PROXY;
    location ^~ /.well-known/acme-challenge/ { root $LAB33_ACME; }
    location / { return 404; }
}
server {
    listen 8443 ssl http2;
    server_name $LAB33_ORIGIN $LAB33_PROXY;
    ssl_certificate $LAB33_CERT/fullchain.pem;
    ssl_certificate_key $LAB33_CERT/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_cache shared:LAB33:1m;
    ssl_session_timeout 10m;
    location / {
        proxy_pass http://127.0.0.1:3100;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header Connection "";
    }
}
EOF
[[ -L "$LAB33_LINK" ]] || ln -s "$LAB33_CONF" "$LAB33_LINK"
nginx -t
systemctl is-active --quiet nginx || systemctl start nginx
systemctl reload nginx
install -d -m 755 /etc/letsencrypt/renewal-hooks/deploy
cat > /etc/letsencrypt/renewal-hooks/deploy/university-lab33-nginx <<'HOOK'
#!/bin/sh
# Managed by university lab 3.3
/usr/sbin/nginx -t && /bin/systemctl reload nginx
HOOK
chmod 755 /etc/letsencrypt/renewal-hooks/deploy/university-lab33-nginx
systemctl enable --now certbot.timer

# Verify certificate/SNI and reverse proxy locally, without DNS/proxy effects.
curl --fail --silent --show-error --max-time 10 \
  --resolve "$LAB33_ORIGIN:8443:127.0.0.1" "https://$LAB33_ORIGIN:8443/api/time"
printf '\n\nГотово. Проверка с вашего компьютера:\nhttps://%s:8443/api/time\nhttps://%s:8443/api/time\n' "$LAB33_ORIGIN" "$LAB33_PROXY"
printf 'Пока оставьте обе записи DNS only. Оранжевое облако включим только для api после проверки.\n'
printf 'Port 443, VPN containers and firewall policies were not reconfigured.\n'

for LAB33_ID in "${LAB33_EXISTING_IDS[@]}"; do
  [[ $(docker inspect --format '{{.State.Running}}' "$LAB33_ID") == true ]] || fail "Ранее работавший контейнер $LAB33_ID сейчас остановлен. Скрипт его не останавливал; проверьте состояние."
done
printf 'Existing containers still running: %s. Docker routing/firewall rules were not changed.\n' "${#LAB33_EXISTING_IDS[@]}"
