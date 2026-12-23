#!/bin/bash
# Essai de bout en bout sur un faux dossier personnel ; ne touche pas aux vrais fichiers.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-dist/essai}"
rm -rf "$OUT"; mkdir -p "$OUT/images"
OUT="$(cd "$OUT" && pwd -P)"
H="$OUT/home"
L="$H/Library"
mkdir -p "$L/Caches/com.exemple.photo" "$L/Caches/org.exemple.musique" "$L/Caches/com.apple.interdit" \
  "$L/Logs/Exemple" "$L/Preferences" "$L/Application Support/com.exemple.atelier" "$L/Group Containers/ABCDE.com.exemple.atelier" \
  "$L/LaunchAgents" "$H/Documents" "$H/Movies" "$H/Applications/Atelier.app/Contents/MacOS"
mkfile 40m "$L/Caches/com.exemple.photo/data"; mkfile 12m "$L/Caches/org.exemple.musique/data"
mkfile 1m "$L/Caches/com.apple.interdit/data"; mkfile 2m "$L/Logs/Exemple/ancien.log"
mkfile 5m "$L/Application Support/com.exemple.atelier/base"; mkfile 130m "$H/Movies/vacances.mov"
mkfile 3m "$H/Applications/Atelier.app/Contents/MacOS/Atelier"
touch "$L/Preferences/com.exemple.atelier.plist" "$L/Group Containers/ABCDE.com.exemple.atelier/x"
printf '<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.exemple.atelier</string><key>CFBundleShortVersionString</key><string>2.1</string></dict></plist>' > "$H/Applications/Atelier.app/Contents/Info.plist"
touch -t 202601010000 "$L/Caches/"* "$L/Logs/Exemple/ancien.log"
# Doublons et traces de navigation factices.
mkfile 2m "$H/Documents/rapport.bin"; cp "$H/Documents/rapport.bin" "$H/Movies/rapport copie.bin"
mkdir -p "$L/Application Support/Google/Chrome/Default/Network"
for name in History Bookmarks Network/Cookies; do echo factice > "$L/Application Support/Google/Chrome/Default/$name"; done
mkdir -p "$L/Safari" "$L/Containers/com.apple.Safari/Data/Library/Cookies"
for name in History.db History.db-wal History.db-shm Bookmarks.plist; do echo factice > "$L/Safari/$name"; done
echo factice > "$L/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"
swift build --product Plumeau
swift build --product PlumeauCLI
( cd "$H" && find . -not -path './.Trash*' -not -path './Library/Application Support/Plumeau*' | sort ) > "$OUT/avant.txt"
PLUMEAU_HOME="$H" PLUMEAU_SNAPSHOTS="$OUT/images" "$(swift build --show-bin-path)/Plumeau" | tee "$OUT/sortie.txt"
if grep -q "ERREUR AFFICHAGE" "$OUT/sortie.txt"; then echo "Un écran déborde de la fenêtre."; exit 1; fi
( cd "$H" && find . -not -path './.Trash*' -not -path './Library/Application Support/Plumeau*' | sort ) > "$OUT/apres.txt"
diff "$OUT/avant.txt" "$OUT/apres.txt" && echo "IDENTIQUE après restauration"

# La commande, sur le même faux dossier.
export PLUMEAU_HOME="$H"
CLI="$(swift build --show-bin-path)/PlumeauCLI"
refuse() { if "$CLI" "$@" >/dev/null 2>&1; then echo "ERREUR, aurait dû être refusé : $*"; exit 1; fi; }
for command in "carte" etat processus "processus processeur" reseau ports "ports udp" nettoyer gros doublons traces applis "desinstaller Atelier" historique; do
  echo "--- plumeau $command"; "$CLI" $command
done
test -e "$L/Caches/com.exemple.photo" && echo "SANS --appliquer : rien n'a bougé"
refuse gros --tout --appliquer; refuse nettoyer --seulement /etc/hosts --appliquer; refuse effacer
"$CLI" nettoyer --json | plutil -convert xml1 -o /dev/null - && echo "JSON valide"
echo "--- plumeau nettoyer --appliquer"; "$CLI" nettoyer --appliquer
test ! -e "$L/Caches/com.exemple.photo"
for id in $("$CLI" historique | awk '/  Mis à la corbeille  / {print $1}'); do "$CLI" restaurer "$id"; done
( cd "$H" && find . -not -path './.Trash*' -not -path './Library/Application Support/Plumeau*' | sort ) | diff "$OUT/avant.txt" - && echo "IDENTIQUE après restauration par la commande"
