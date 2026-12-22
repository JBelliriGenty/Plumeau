#!/bin/bash
# Installe ou met à jour Plumeau : la dernière version publiée ou, s'il n'y en a pas encore, une compilation du code.
# L'ancienne version va à la corbeille, ou reste dans Téléchargements si macOS n'a pas la commande trash. PLUMEAU_DOSSIER change le dossier d'installation.
# PLUMEAU_COMPILER=1 compile le code le plus récent sans attendre sa publication.
set -euo pipefail

arreter() { echo "$1" >&2; exit 1; }

installer() {
  local ancienne="" depot=https://github.com/JBelliriGenty/Plumeau travail dossier page version archive attendu recu neuve
  [ "$(uname)" = Darwin ] || arreter "Plumeau ne fonctionne que sur Mac."
  [ "$(id -u)" -ne 0 ] || arreter "Relancez sans sudo."
  travail="$(mktemp -d)"
  trap "rm -rf '$travail'" EXIT

  dossier="${PLUMEAU_DOSSIER:-}"
  if [ -z "$dossier" ]; then
    dossier="$HOME/Applications"
    if [ ! -e "$dossier/Plumeau.app" ] && [ -e /Applications/Plumeau.app ]; then dossier=/Applications; fi
  fi

  page="$(curl -fsSL -o /dev/null -w '%{url_effective}' "$depot/releases/latest")" || arreter "GitHub ne répond pas."
  if [ -z "${PLUMEAU_COMPILER:-}" ] && [[ "$page" =~ /releases/tag/v([0-9]+(\.[0-9]+)+)$ ]]; then
    version="${BASH_REMATCH[1]}"
    echo "Téléchargement de Plumeau $version…"
    archive="$travail/Plumeau-$version.zip"
    curl -fsSL -o "$archive" "$depot/releases/download/v$version/Plumeau-$version.zip"
    attendu="$(curl -fsSL "https://api.github.com/repos/JBelliriGenty/Plumeau/releases/tags/v$version" | grep -Eo 'sha256:[0-9a-f]{64}' | head -1 | cut -d: -f2)" || true
    recu="$(shasum -a 256 "$archive" | cut -d' ' -f1)"
    [ -n "$attendu" ] && [ "$attendu" = "$recu" ] || arreter "Le fichier reçu ne correspond pas à celui publié. Rien n'a été installé."
    ditto -x -k "$archive" "$travail/neuve"
    neuve="$travail/neuve/Plumeau.app"
  else
    if ! xcode-select -p >/dev/null 2>&1; then
      xcode-select --install || true
      arreter "Acceptez l'installation des outils d'Apple, attendez la fin, puis relancez cette commande."
    fi
    echo "Compilation du code, environ deux minutes…"
    git clone -q --depth 1 "$depot" "$travail/code"
    (cd "$travail/code" && bash scripts/build-app.sh) >"$travail/compilation.log" 2>&1 </dev/null \
      || { tail -20 "$travail/compilation.log" >&2; arreter "La compilation a échoué. Rien n'a été installé."; }
    neuve="$travail/code/dist/Plumeau.app"
  fi
  codesign --verify --deep --strict "$neuve" || arreter "La nouvelle version est incomplète. Rien n'a été installé."

  if [ -z "${PLUMEAU_DOSSIER:-}" ] && pgrep -xq Plumeau; then
    echo "Quittez Plumeau (Cmd+Q) : l'installation continuera toute seule."
    while pgrep -xq Plumeau; do sleep 1; done
  fi

  mkdir -p "$dossier"
  if [ -e "$dossier/Plumeau.app" ]; then
    # Sans « .app », sinon macOS peut donner l'accès au disque à l'ancienne copie plutôt qu'à la nouvelle.
    ancienne="$HOME/Downloads/Plumeau-$(date +%Y%m%d-%H%M%S).ancien"
    mv "$dossier/Plumeau.app" "$ancienne" || arreter "macOS empêche de remplacer Plumeau. Autorisez le Terminal dans Réglages Système, Confidentialité et sécurité, Gestion des apps."
    mv "$neuve" "$dossier/" || { mv "$ancienne" "$dossier/Plumeau.app"; arreter "Échec, l'ancienne version a été remise en place."; }
  else
    mv "$neuve" "$dossier/"
  fi
  echo "Installé dans $dossier."
  "$dossier/Plumeau.app/Contents/Helpers/plumeau" version || true
  if [ -n "$ancienne" ]; then
    if [ -x /usr/bin/trash ] && /usr/bin/trash "$ancienne"; then echo "Ancienne version mise à la corbeille."
    else echo "Ancienne version gardée : $ancienne"; fi
  fi
  if [ -z "${PLUMEAU_DOSSIER:-}" ]; then open "$dossier/Plumeau.app"; fi
}

installer
