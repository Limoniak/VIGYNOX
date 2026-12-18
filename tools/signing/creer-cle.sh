#!/usr/bin/env bash
# Clé de signature des APK : à lancer UNE fois, sur ton ordinateur (pas dans une session Claude).
# Crée la clé avec un mot de passe aléatoire, la donne aux secrets GitHub du dépôt, et en garde une copie
# dans le dossier donné (défaut : ~/vigynox-signature). Le mot de passe n'est jamais affiché.
# Demande : keytool (Java 17+), openssl, gh connecté au compte du dépôt (gh auth login).
# Clé perdue = plus aucune mise à jour possible : range le dossier dans ton gestionnaire de mots de passe.
set -euo pipefail
repo=Limoniak/frigate-mobile
dir=${1:-$HOME/vigynox-signature}
for tool in keytool openssl gh; do
  command -v "$tool" >/dev/null || { echo "Il manque $tool." >&2; exit 1; }
done
if [ -e "$dir/vigynox.jks" ]; then
  echo "Une clé existe déjà dans $dir : rien n'est remplacé (les apps installées la demandent)." >&2
  exit 1
fi
umask 077
mkdir -p "$dir"
VIGYNOX_PASS=$(openssl rand -hex 24)
export VIGYNOX_PASS
keytool -genkeypair -noprompt -keystore "$dir/vigynox.jks" -storetype PKCS12 -alias vigynox \
  -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=VIGYNOX" \
  -storepass:env VIGYNOX_PASS -keypass:env VIGYNOX_PASS
printf 'Alias : vigynox\nMot de passe (magasin et clé) : %s\n' "$VIGYNOX_PASS" > "$dir/mot-de-passe.txt"
base64 < "$dir/vigynox.jks" | tr -d '\n' | gh secret set ANDROID_KEYSTORE_BASE64 -R "$repo"
printf %s "$VIGYNOX_PASS" | gh secret set ANDROID_STORE_PASSWORD -R "$repo"
printf %s "$VIGYNOX_PASS" | gh secret set ANDROID_KEY_PASSWORD -R "$repo"
printf vigynox | gh secret set ANDROID_KEY_ALIAS -R "$repo"
echo "Clé créée et donnée à GitHub. Copie de sauvegarde : $dir"
echo "Empreinte du certificat (à comparer avec celle qu'affiche Obtainium) :"
keytool -list -keystore "$dir/vigynox.jks" -storepass:env VIGYNOX_PASS | grep -i sha-256 || true
