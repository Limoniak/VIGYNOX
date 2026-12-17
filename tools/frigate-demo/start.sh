#!/usr/bin/env bash
# Frigate de démo pour les tests sur vrai serveur : 3 caméras (vidéos d'exemple Intel en boucle), détection CPU,
# authentification, compte viewer « lecteur ». Demande Docker. Usage : tools/frigate-demo/start.sh [dossier]
# Les mots de passe générés restent dans <dossier>/admin.pw et viewer.pw (droits 600), jamais affichés.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mkdir -p "${1:-$here/work}" && cd "${1:-$here/work}" && pwd)
mkdir -p "$work/config" "$work/storage/samples"
umask 077

for f in people-detection car-detection person-bicycle-car-detection; do
  [ -f "$work/storage/samples/$f.mp4" ] ||
    curl -fsSL -o "$work/storage/samples/$f.mp4" "https://raw.githubusercontent.com/intel-iot-devkit/sample-videos/master/$f.mp4"
done

# Premier lancement : base neuve, Frigate affiche alors le mot de passe admin une seule fois.
fresh=0
if [ ! -s "$work/admin.pw" ]; then
  fresh=1
  rm -f "$work/config/frigate.db"*
  cp "$here/config.yml" "$work/config/config.yml"
fi

docker rm -f frigate-demo >/dev/null 2>&1 || true
docker run -d --name frigate-demo --network host --shm-size=512m \
  -v "$work/config:/config" -v "$work/storage:/media/frigate" \
  -e TZ=Europe/Paris -e GO2RTC_ALLOW_ARBITRARY_EXEC=true \
  ghcr.io/blakeblackshear/frigate:stable >/dev/null

if [ $fresh = 1 ]; then
  for _ in $(seq 90); do
    pw=$(docker logs frigate-demo 2>&1 | grep -oE 'Password: [0-9a-f]+' | tail -1 | cut -d' ' -f2 || true)
    [ -n "$pw" ] && break
    sleep 2
  done
  [ -n "$pw" ] || { echo "mot de passe admin introuvable dans les journaux" >&2; exit 1; }
  printf '%s' "$pw" > "$work/admin.pw"
fi

jar=$(mktemp)
trap 'rm -f "$jar"' EXIT
for _ in $(seq 60); do
  code=$(curl -sk -c "$jar" -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' \
    --data-binary @<(printf '{"user":"admin","password":"%s"}' "$(cat "$work/admin.pw")") https://127.0.0.1:8971/api/login || true)
  [ "$code" = 200 ] && break
  sleep 2
done
[ "$code" = 200 ] || { echo "connexion admin impossible (code $code)" >&2; exit 1; }

if [ $fresh = 1 ]; then
  openssl rand -hex 12 > "$work/viewer.pw"
  curl -sfk -b "$jar" -o /dev/null -H 'Content-Type: application/json' \
    --data-binary @<(printf '{"username":"lecteur","password":"%s","role":"viewer"}' "$(cat "$work/viewer.pw")") \
    https://127.0.0.1:8971/api/users
fi

pin=$(openssl s_client -connect 127.0.0.1:8971 </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':')
cat <<MSG
Frigate de démo prêt sur https://127.0.0.1:8971 (détections au bout d'une minute environ).
export FRIGATE_DEMO=https://127.0.0.1:8971 FRIGATE_DEMO_DIR=$work FRIGATE_DEMO_PIN=$pin
MSG
