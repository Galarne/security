# senv : .env chiffré avec age + YubiKey (age-plugin-yubikey)
# Version 0.8
#
# Compatible bash 3.2+ et zsh : Linux, macOS, Windows (Git Bash / MSYS2), WSL.
# Autocomplétion des commandes et des fichiers en bash et en zsh.
#
# Clé principale : une seule clé chiffre (recipients.txt), post-quantique
# par défaut (hybride ML-KEM-768 + P-256, age1tagpq1..., age-plugin-yubikey
# 0.6+, age 1.3+ ; https://age-encryption.org/pq-warning). Les autres clés
# "toucher sans PIN" de la YubiKey servent encore à déchiffrer : un fichier
# qui n'est pas chiffré avec la clé principale est signalé, et load propose
# de le rechiffrer. Rotation : senv create-new-encryption-key.
#
# Installation complète après un git clone :
#     bash senv.sh setup
#
# Commandes :
#     senv setup              installation + ~/.bashrc / ~/.zshrc + dépendances + clé YubiKey
#     senv create-new-encryption-key [nom]  nouvelle clé post-quantique, qui devient la clé principale
#     senv setup-key [nom]    alias de create-new-encryption-key
#     senv remove-encryption-key  liste les clés (techno, date) et supprime celle choisie
#     senv register           enregistre les identités YubiKey et la clé principale
#     senv init [.env] [sortie]  chiffre un .env en clair vers <.env>.secure (vide si .env absent)
#     senv decode [fichier] [sortie]  déchiffre .env.secure vers un .env en clair
#     senv load   [fichier]   déchiffre et charge les variables dans le shell courant
#     senv set    [fichier]   alias de load
#     senv unset  [fichier]   déchiffre et supprime ces variables du shell courant
#     senv edit   [fichier]   déchiffre, ouvre dans vim, rechiffre, propose de charger
#     senv rotate [fichier]   rechiffre le fichier avec la clé principale
#     senv rekey  [fichier]   alias de rotate
#     senv version            affiche la version
#     senv help               aide
#
# Fichier chiffré : celui passé en paramètre, sinon ./.env.secure (dossier courant).
# Chaque projet a ainsi son propre .env.secure.
#
# Variable optionnelle :
#     SENV_DIR   dossier de config     (défaut : ~/.config/senv)
#                identity.txt       toutes les clés (déchiffrement)
#                main-identity.txt  la clé principale (déchiffrement)
#                recipients.txt     la clé principale (chiffrement)
#                usage.txt          historique local : dernière utilisation de
#                                   chaque clé, clé de chaque fichier (aucun secret)

# Version affichée au début de chaque commande (permet de vérifier
# que la mise à jour a bien été prise en compte).
SENV_VERSION=0.8

# Chemin de ce fichier et mode de chargement : sourcé (fonction senv dans le
# shell) ou exécuté directement (bash senv.sh setup).
# zsh : ${(%):-%x} donne le fichier en cours de lecture ; passé par eval
# car cette syntaxe n'est pas valide en bash.
if [ -n "${ZSH_VERSION:-}" ]; then
  eval '_senv_self=${(%):-%x}'
  case "${ZSH_EVAL_CONTEXT:-}" in *:file*) _senv_main= ;; *) _senv_main=1 ;; esac
else
  _senv_self=${BASH_SOURCE[0]}
  if [ "$_senv_self" = "$0" ]; then _senv_main=1; else _senv_main=; fi
fi

# Chemin absolu de ce fichier, mémorisé au chargement (utilisé par setup).
_SENV_SRC="$(cd "$(dirname "$_senv_self")" && pwd -P)/$(basename "$_senv_self")"
unset _senv_self

_SENV_CMDS="setup create-new-encryption-key setup-key remove-encryption-key register init decode load set unset edit rotate rekey version help"

senv() {
  # zsh : comportement sh (découpage des mots, trap EXIT des sous-shells,
  # tableaux...) pour senv et toutes les fonctions qu'elle appelle.
  # -L : options restaurées au retour ; les export de load restent.
  # +m : sans job control, un pipeline lancé dans un sous-shell ( ... )
  # (init : printf | age) prend le terminal et zsh ne le rend pas au
  # sous-shell : le read suivant (_senv_ask) échouait aussitôt.
  [ -n "${ZSH_VERSION:-}" ] && { emulate -L sh; set +m; }
  local cfg="${SENV_DIR:-$HOME/.config/senv}"
  local file="${2:-.env.secure}"
  local id="$cfg/identity.txt"
  local rcp="$cfg/recipients.txt"

  echo "senv: version $SENV_VERSION" >&2

  case "${1:-}" in
    version|-v|--version) return 0 ;;
    setup) _senv_setup "$cfg" "$id" "$rcp"; return ;;
    ""|help|-h|--help) _senv_usage; return 0 ;;
    create-new-encryption-key|setup-key|remove-encryption-key|register|init|decode|load|set|unset|edit|rotate|rekey) ;;
    *) echo "senv: commande inconnue : $1" >&2; _senv_usage; return 2 ;;
  esac

  _senv_check_deps || return 1

  case "$1" in
    create-new-encryption-key|setup-key)
               _senv_new_key "${2:-senv-$(date +%Y%m%d)}" "$cfg" "$id" "$rcp" ;;
    register)  _senv_register "$cfg" "$id" "$rcp" ;;
    init)      _senv_import "${2:-.env}" "${3:-}" "$rcp" ;;
    decode)    _senv_decode "$file" "${3:-}" "$cfg" ;;
    load|set)  _senv_set "$file" "$cfg" "$rcp" ;;
    unset)     _senv_unset "$file" "$cfg" ;;
    edit)      _senv_edit_load "$file" "$cfg" "$rcp" ;;
    rotate|rekey) _senv_rekey "$file" "$cfg" "$rcp" ;;
    remove-encryption-key) _senv_remove_key "$cfg" "$id" "$rcp" ;;
  esac
}

_senv_usage() {
  cat >&2 <<'EOF'
usage: senv <commande> [arguments]

Installation :
  setup                   installation, ~/.bashrc / ~/.zshrc, dépendances, clé YubiKey
  register                enregistre les identités et la clé principale de la YubiKey

Clé principale (une seule clé chiffre, les autres déchiffrent encore) :
  create-new-encryption-key [nom]
                          crée une clé post-quantique sur la YubiKey (toucher,
                          sans PIN), qui devient la clé principale
  setup-key [nom]         alias de create-new-encryption-key
  remove-encryption-key   liste les clés (techno, date de création, dernière
                          utilisation sur cette machine) et supprime celle
                          choisie de la YubiKey (sauf la clé principale) ;
                          propose d'abord de rechiffrer les fichiers connus
                          qui l'utilisent encore
  rotate [fichier]        rechiffre le fichier avec la clé principale
  rekey [fichier]         alias de rotate

Fichiers (par défaut ./.env.secure dans le dossier courant) :
  init [.env] [sortie]    chiffre un .env en clair (défaut ./.env)
                          vers sortie (défaut : <.env>.secure, ex. .env.prod.secure)
                          crée un fichier chiffré vide si le .env est absent
  decode [fichier] [sortie]
                          déchiffre vers un .env en clair
                          (défaut : nom sans .secure, ex. .env.prod.secure -> .env.prod)
  load [fichier]          charge les variables dans le shell courant ; propose de
                          rechiffrer si ce n'est pas la clé principale
  set [fichier]           alias de load
  unset [fichier]         supprime ces variables du shell courant
  edit [fichier]          édite dans vim puis rechiffre (crée le fichier si absent)
                          et propose de charger les variables (un seul toucher)

  version                 affiche la version
  help                    cette aide

Exemples :
  cd mon-projet && senv init && senv load
  senv load ~/projets/api/.env.secure
  senv decode            # ./.env.secure -> ./.env (en clair)
  senv create-new-encryption-key   # rotation de la clé principale
EOF
}

_senv_os() {
  case "$(uname -s)" in
    Darwin) echo macos ;;
    MINGW*|MSYS*|CYGWIN*) echo windows ;;
    *) echo linux ;;
  esac
}

# Question oui/non : affiche "senv: $1 [O/n]" (ou [o/N]) sur stderr et lit
# la réponse sur l'entrée standard. Accepte o, oui, y, yes, n, non, no, en
# majuscules ou minuscules ; Entrée seule donne la réponse par défaut
# ($2 : o ou n). Toute autre réponse est redemandée. En fin d'entrée :
# réponse $3 (défaut : $2), pour ne pas boucler sans fin.
# Retour : 0 pour oui, 1 pour non.
_senv_ask() {
  local q=$1 def=$2 eofans=${3:-$2} hint='[o/N]' ans eof
  [ "$def" = o ] && hint='[O/n]'
  while :; do
    printf 'senv: %s %s ' "$q" "$hint" >&2
    eof=
    read -r ans || { eof=1; echo >&2; }
    ans=${ans//[[:space:]]/}
    [ -z "$ans" ] && ans=$def
    [ -n "$eof" ] && ans=$eofans
    case "$ans" in
      [oOyY]|[oO][uU][iI]|[yY][eE][sS]) return 0 ;;
      [nN]|[nN][oO][nN]|[nN][oO]) return 1 ;;
    esac
    echo "senv: réponse non comprise : '$ans' (o/oui ou n/non)" >&2
  done
}

# Liste (sur stdout) les binaires requis absents du PATH.
_senv_missing_deps() {
  local c
  for c in age age-plugin-yubikey vim; do
    command -v "$c" >/dev/null 2>&1 || echo "$c"
  done
}

_senv_check_deps() {
  local c missing
  missing=$(_senv_missing_deps)
  [ -z "$missing" ] && return 0
  for c in $missing; do
    echo "senv: '$c' introuvable dans le PATH" >&2
  done
  _senv_install_hint
  return 1
}

_senv_install_hint() {
  case "$(_senv_os)" in
    macos)
      echo "      brew install age age-plugin-yubikey" >&2 ;;
    windows)
      echo "      winget install FiloSottile.age" >&2
      echo "      age-plugin-yubikey : https://github.com/str4d/age-plugin-yubikey/releases" >&2
      echo "      (placer age-plugin-yubikey.exe dans le PATH)" >&2 ;;
    linux)
      echo "      sudo apt install age pcscd   (ou dnf / pacman)" >&2
      echo "      age-plugin-yubikey : paquet de la distribution, ou" >&2
      echo "      https://github.com/str4d/age-plugin-yubikey/releases" >&2 ;;
  esac
}

# Gestionnaire de paquets disponible pour ce système (vide si aucun).
_senv_pkg_manager() {
  local m
  case "$(_senv_os)" in
    macos)   m=brew ;;
    windows) m=winget ;;
    linux)
      for m in apt-get dnf pacman zypper; do
        command -v "$m" >/dev/null 2>&1 && { echo "$m"; return 0; }
      done
      return 1 ;;
  esac
  command -v "$m" >/dev/null 2>&1 && echo "$m"
}

# Paquet(s) fournissant un binaire pour un gestionnaire donné (vide si aucun).
_senv_pkg_name() {
  case "$1:$2" in
    *:vim)                     ;; # fourni par le système (macOS, Git Bash, Linux)
    winget:age)                echo FiloSottile.age ;;
    winget:age-plugin-yubikey) ;; # absent de winget
    brew:*)                    echo "$2" ;;
    apt-get:age-plugin-yubikey|zypper:age-plugin-yubikey)
                               echo "age-plugin-yubikey pcscd" ;;
    dnf:age-plugin-yubikey)    echo "age-plugin-yubikey pcsc-lite" ;;
    pacman:age-plugin-yubikey) echo "age-plugin-yubikey pcsclite" ;;
    *:*)                       echo "$2" ;;
  esac
}

# Propose d'installer les dépendances manquantes, puis revérifie.
_senv_install_deps() {
  local missing mgr c pkgs="" manual="" p
  missing=$(_senv_missing_deps)
  [ -z "$missing" ] && return 0

  echo "senv: dépendances manquantes :" $missing >&2
  mgr=$(_senv_pkg_manager)
  if [ -z "$mgr" ]; then
    case "$(_senv_os)" in
      macos)   echo "senv: Homebrew introuvable : https://brew.sh" >&2 ;;
      windows) echo "senv: winget introuvable (App Installer, Microsoft Store)" >&2 ;;
      linux)   echo "senv: aucun gestionnaire de paquets reconnu" >&2 ;;
    esac
    _senv_check_deps
    return 1
  fi

  for c in $missing; do
    p=$(_senv_pkg_name "$mgr" "$c")
    if [ -n "$p" ]; then pkgs="$pkgs $p"; else manual="$manual $c"; fi
  done

  if [ -n "$pkgs" ]; then
    echo "senv: installation proposée via $mgr :$pkgs" >&2
    if ! _senv_ask "installer maintenant ?" o; then
      echo "senv: installation ignorée" >&2
    else
        case "$mgr" in
          brew)    brew install $pkgs ;;
          winget)
            local rc=0
            for p in $pkgs; do
              winget install --id "$p" -e \
                --accept-source-agreements --accept-package-agreements || rc=1
            done
            # winget ne met pas à jour le PATH du shell courant
            if [ -n "${LOCALAPPDATA:-}" ]; then
              PATH="$PATH:$(cygpath -u "$LOCALAPPDATA")/Microsoft/WinGet/Links"
            fi
            [ $rc -eq 0 ] ;;
          apt-get) sudo apt-get install -y $pkgs ;;
          dnf)     sudo dnf install -y $pkgs ;;
          pacman)  sudo pacman -S --needed $pkgs ;;
          zypper)  sudo zypper install -y $pkgs ;;
        esac || echo "senv: l'installation via $mgr a échoué" >&2
        case "$pkgs" in
          *pcsc*) echo "senv: pensez à activer pcscd : sudo systemctl enable --now pcscd.socket" >&2 ;;
        esac
    fi
  fi

  [ -n "$manual" ] && echo "senv: à installer manuellement :$manual" >&2
  hash -r
  _senv_check_deps
}

# Ajoute une ligne à un fichier si elle n'y figure pas déjà.
_senv_add_line() {
  local f=$1 pattern=$2 line=$3
  if [ -f "$f" ] && grep -qF "$pattern" "$f"; then
    echo "senv: $f déjà configuré" >&2
    return 0
  fi
  printf '\n%s\n' "$line" >> "$f" && echo "senv: $f mis à jour" >&2
}

# Installation complète : fichier, ~/.bashrc / ~/.zshrc, dépendances, clé.
# Le fichier et les fichiers du shell sont installés en premier, quoi qu'il arrive
# ensuite : un échec des dépendances ou de la YubiKey n'empêche pas
# d'avoir la commande senv (setup, setup-key, register restent utilisables).
_senv_setup() {
  local cfg=$1 id=$2 rcp=$3 os dest rc=0 zrc line keys
  os=$(_senv_os)
  dest="$cfg/senv.sh"
  echo "senv: système détecté : $os" >&2

  # 1. Fichier senv.sh : lien symbolique (Linux, macOS) ou copie (Windows,
  #    où les liens demandent le mode développeur et que Git Bash copie de toute façon).
  #    Copie en secours si le lien échoue.
  mkdir -p "$cfg" || echo "senv: impossible de créer $cfg" >&2
  if [ "$_SENV_SRC" = "$dest" ]; then
    echo "senv: $dest déjà en place" >&2
  elif [ "$os" != windows ] && ln -sfn "$_SENV_SRC" "$dest" 2>/dev/null; then
    echo "senv: lien -> $dest -> $_SENV_SRC (suit les git pull)" >&2
  elif rm -f "$dest" && cp -f "$_SENV_SRC" "$dest"; then
    echo "senv: copie -> $dest (relancez 'senv setup' depuis le dépôt après un git pull)" >&2
  else
    echo "senv: échec de l'installation de $dest" >&2
    rc=1
  fi

  # 2. ~/.bashrc (et ~/.bash_profile pour les shells de login : macOS, Git Bash),
  #    plus ~/.zshrc si zsh est utilisé (shell de login, shell courant ou
  #    ~/.zshrc existant). Le même fichier senv.sh sert aux deux shells.
  line='# senv
[ -f "$HOME/.config/senv/senv.sh" ] && . "$HOME/.config/senv/senv.sh"'
  _senv_add_line "$HOME/.bashrc" '.config/senv/senv.sh' "$line"
  if [ "$os" != linux ]; then
    _senv_add_line "$HOME/.bash_profile" '.bashrc' \
      '[ -f "$HOME/.bashrc" ] && . "$HOME/.bashrc"'
  fi
  zrc="${ZDOTDIR:-$HOME}/.zshrc"
  if [ "${SHELL##*/}" = zsh ] || [ -n "${ZSH_VERSION:-}" ] || [ -f "$zrc" ]; then
    _senv_add_line "$zrc" '.config/senv/senv.sh' "$line"
  fi

  # 3. Dépendances (installation proposée si besoin)
  if ! _senv_install_deps; then
    echo "senv: senv est installé, mais la clé n'est pas configurée." >&2
    echo "      Installez les dépendances puis relancez 'senv setup'." >&2
    return 1
  fi

  # 4. Clé YubiKey : réutiliser une clé age post-quantique "toucher sans PIN"
  #    ou en créer une. Une clé non post-quantique seule : création proposée,
  #    l'ancienne clé restant utilisable pour déchiffrer.
  keys=$(age-plugin-yubikey --list 2>/dev/null | _senv_touch_only)
  if printf '%s\n' "$keys" | _senv_pq_only | grep -q '^age1'; then
    echo "senv: clé age post-quantique (toucher, sans PIN) trouvée sur la YubiKey :" >&2
    printf '%s\n' "$keys" | _senv_pq_only >&2
    if _senv_ask "la réutiliser (o) ou en créer une nouvelle (n) ?" o; then
      _senv_register "$cfg" "$id" "$rcp" || rc=1
    else
      _senv_new_key senv "$cfg" "$id" "$rcp" || rc=1
    fi
  elif printf '%s\n' "$keys" | grep -q '^age1'; then
    echo "senv: la clé age de la YubiKey n'est pas post-quantique :" >&2
    printf '%s\n' "$keys" >&2
    echo "      une nouvelle clé post-quantique deviendrait la clé principale," >&2
    echo "      l'ancienne restant utilisable pour déchiffrer." >&2
    _senv_new_key senv "$cfg" "$id" "$rcp" || _senv_register "$cfg" "$id" "$rcp" || rc=1
  else
    echo "senv: aucune clé age 'toucher sans PIN' sur la YubiKey (est-elle branchée ?)" >&2
    _senv_new_key senv "$cfg" "$id" "$rcp" || rc=1
  fi
  if [ $rc -ne 0 ]; then
    echo "senv: senv est installé, mais la clé n'est pas configurée." >&2
    echo "      Branchez la YubiKey puis : 'senv create-new-encryption-key' ou 'senv register'." >&2
    return 1
  fi

  echo "senv: terminé. Ouvrez un nouveau terminal (ou '. ~/.bashrc' / '. ~/.zshrc')," >&2
  echo "      puis 'senv init' (convertit .env) ou 'senv edit' dans le dossier d'un projet." >&2
}

# Crée une clé age dans un slot libre de la YubiKey. Le toucher est imposé
# par la clé elle-même (touch policy always) et aucun PIN n'est demandé au
# déchiffrement (pin policy never) : chaque age est un nouveau processus,
# donc 'once' redemanderait le PIN à chaque lecture.
# Type tagpq : hybride ML-KEM-768 + P-256 (age1tagpq1...), résistant à un
# futur ordinateur quantique (age-plugin-yubikey 0.6+). Les clés existantes
# ne sont pas touchées.
_senv_setup_key() {
  local name=$1
  echo "senv: clés age déjà présentes sur la YubiKey :" >&2
  age-plugin-yubikey --list >&2 || return 1
  _senv_ask "créer une nouvelle clé post-quantique '$name' (toucher obligatoire) ?" n ||
    { echo "senv: abandon" >&2; return 1; }
  echo "senv: saisissez le PIN (création uniquement) puis touchez la YubiKey quand elle clignote..." >&2
  age-plugin-yubikey --generate \
    --type tagpq \
    --name "$name" \
    --touch-policy always \
    --pin-policy never > /dev/null || {
    echo "senv: échec de la création de la clé" >&2
    echo "      Clé post-quantique : age-plugin-yubikey 0.6 ou plus récent requis" >&2
    echo "      (age-plugin-yubikey --version)." >&2
    echo "      Si l'erreur concerne la clé de gestion (management key, YubiKey 5.7+ en AES," >&2
    echo "      non géré par les versions antérieures à 0.6) :" >&2
    echo "      ykman piv access change-management-key -a TDES --generate --protect" >&2
    echo "      puis relancez 'senv setup'." >&2
    return 1
  }
}

# Rotation : crée une clé post-quantique et en fait la clé principale.
# Les autres clés restent dans identity.txt pour déchiffrer les fichiers
# existants ; load propose de les rechiffrer au fil de l'eau.
_senv_new_key() {
  local name=$1 cfg=$2 id=$3 rcp=$4 before new
  before=$(age-plugin-yubikey --list 2>/dev/null | grep '^age1')
  _senv_setup_key "$name" || return 1
  new=$(age-plugin-yubikey --list | _senv_touch_only | grep '^age1' |
    grep -vxF "$before" | tail -n 1)
  [ -n "$new" ] || { echo "senv: nouvelle clé introuvable sur la YubiKey" >&2; return 1; }
  _senv_register "$cfg" "$id" "$rcp" "$new" || return 1
  echo "senv: les fichiers existants restent lisibles avec l'ancienne clé ;" >&2
  echo "      'senv load' propose de les rechiffrer, ou 'senv rotate [fichier]'." >&2
}

# Filtre la sortie de age-plugin-yubikey (--identity ou --list) : ne garde
# que les clés "PIN policy: Never" + "Touch policy: Always". Chaque bloc est
# fait de lignes de commentaire suivies de la ligne de clé.
_senv_touch_only() {
  awk '
    /^#/ { blk = blk $0 "\n"; next }
    /^[[:space:]]*$/ { next }
    {
      b = tolower(blk)
      if (b ~ /pin policy: *never/ && b ~ /touch policy: *always/)
        printf "%s%s\n\n", blk, $0
      blk = ""
    }'
}

# Ne garde que les blocs de clés post-quantiques (age1tagpq1 / age1pq1).
_senv_pq_only() {
  awk '
    /^#/ { blk = blk $0 "\n"; next }
    /^[[:space:]]*$/ { next }
    {
      if ((blk $0) ~ /age1(tag)?pq1/) printf "%s%s\n\n", blk, $0
      blk = ""
    }'
}

# Ne garde que le bloc dont la ligne de clé vaut $1, ou dont la ligne
# '# Serial: ..., Slot: ...' vaut $2 (pour retrouver dans --identity,
# dont la ligne de clé ne contient pas le destinataire, une clé de --list).
_senv_pick() {
  SENV_K=$1 SENV_S=${2:-} awk '
    /^#/ { blk = blk $0 "\n"; if ($0 ~ /Serial:/) ser = $0; next }
    /^[[:space:]]*$/ { next }
    {
      if ($0 == ENVIRON["SENV_K"] || (ser != "" && ser == ENVIRON["SENV_S"]))
        printf "%s%s\n\n", blk, $0
      blk = ""; ser = ""
    }'
}

# Tableau des clés de --list, une ligne par clé, champs séparés par
# "|" : série, slot, nom, date de création, destinataire.
_senv_key_table() {
  awk '
    { sub(/\r$/, "") }
    /^#/ {
      if ($0 ~ /Serial:/) {
        ser = $0; sub(/.*Serial: */, "", ser); sub(/,.*/, "", ser)
        slot = $0; sub(/.*Slot: */, "", slot)
      } else if ($0 ~ /Name:/) { name = $0; sub(/.*Name: */, "", name) }
      else if ($0 ~ /Created:/) { cr = $0; sub(/.*Created: */, "", cr) }
      next
    }
    /^[[:space:]]*$/ { next }
    { printf "%s|%s|%s|%s|%s\n", ser, slot, name, cr, $0; ser = slot = name = cr = "" }'
}

# remove-encryption-key : liste les clés age de la YubiKey (techno, date de
# création, clé principale), puis supprime celle choisie avec ykman.
# La clé principale ne peut pas être supprimée. Les slots de
# age-plugin-yubikey (1 à 20) sont les slots PIV "retired" 82 à 95 (hexa).
# Sans le certificat, age-plugin-yubikey n'utilise plus la clé ; la clé
# privée est effacée aussi si la YubiKey le permet (firmware 5.7+).
_senv_remove_key() (
  cfg=$1 id=$2 rcp=$3 u="$1/usage.txt"
  main=$(_senv_main_key "$rcp")
  list=$(age-plugin-yubikey --list | _senv_key_table) || exit 1
  [ -n "$list" ] || { echo "senv: aucune clé age sur la YubiKey" >&2; exit 1; }

  n=0
  echo "senv: clés age de la YubiKey :" >&2
  while IFS="|" read -r ser slot name cr key; do
    n=$((n + 1))
    case $key in
      age1tagpq1*|age1pq1*) tech="post-quantique (ML-KEM-768 + P-256)" ;;
      *) tech="classique P-256, NON post-quantique" ;;
    esac
    mark=
    [ "$key" = "$main" ] && mark="  [clé principale]"
    last=$(SENV_K=$key awk -F'|' '$1 == "K" && $2 == ENVIRON["SENV_K"] { print $3 }' "$u" 2>/dev/null)
    printf '  %d. %s - %s - créée : %s - slot %s%s\n      dernière utilisation ici : %s\n' \
      "$n" "${name:-sans nom}" "$tech" "${cr:-date inconnue}" "$slot" "$mark" \
      "${last:-aucune trace}" >&2
  done <<EOF
$list
EOF

  printf 'senv: numéro de la clé à supprimer (Entrée : abandon) : ' >&2
  read -r num || num=
  case $num in
    ''|*[!0-9]*) echo "senv: abandon" >&2; exit 1 ;;
  esac
  [ "$num" -ge 1 ] && [ "$num" -le $n ] || { echo "senv: numéro invalide : $num" >&2; exit 1; }
  IFS="|" read -r ser slot name cr key <<EOF
$(printf '%s\n' "$list" | sed -n "${num}p")
EOF
  if [ "$key" = "$main" ]; then
    echo "senv: c'est la clé principale : créez d'abord sa remplaçante" >&2
    echo "      (senv create-new-encryption-key)" >&2
    exit 1
  fi

  hex=$(printf '%x' $((0x81 + slot)))

  # Fichiers de cette machine dont la dernière clé connue est celle-ci
  # (historique usage.txt) : rechiffrement proposé avant la suppression.
  files=$(_senv_files_of "$u" "$key")
  if [ -n "$files" ]; then
    echo "senv: fichiers de cette machine encore chiffrés avec '${name:-sans nom}' :" >&2
    printf '%s\n' "$files" | sed 's/^/      /' >&2
    if _senv_ask "les rechiffrer maintenant avec la clé principale ?" o; then
      while IFS= read -r p <&4; do
        _senv_rekey "$p" "$cfg" "$rcp"
      done 4<<EOF
$files
EOF
      files=$(_senv_files_of "$u" "$key")
    fi
  fi
  if [ -n "$files" ]; then
    echo "senv: ATTENTION, ces fichiers deviendront illisibles :" >&2
    printf '%s\n' "$files" | sed 's/^/      /' >&2
  elif [ -z "$(SENV_K=$key awk -F'|' '$1 == "K" && $2 == ENVIRON["SENV_K"]' "$u" 2>/dev/null)" ]; then
    echo "senv: aucune trace d'utilisation de cette clé sur cette machine." >&2
    echo "      Vérifiez vos autres machines et dépôts avant de la supprimer." >&2
  else
    echo "senv: aucun fichier connu de cette machine n'utilise encore cette clé." >&2
  fi
  echo "senv: les fichiers encore chiffrés avec '${name:-sans nom}' ne pourront plus être" >&2
  echo "      déchiffrés : rechiffrez-les avant (senv load ou senv rotate [fichier])." >&2
  _senv_ask "supprimer définitivement '${name:-sans nom}' (slot PIV $hex) ?" n ||
    { echo "senv: abandon" >&2; exit 1; }

  if ! command -v ykman >/dev/null 2>&1; then
    echo "senv: ykman introuvable (https://developers.yubico.com/yubikey-manager/)." >&2
    echo "      À lancer à la main, puis 'senv register' :" >&2
    echo "      ykman --device $ser piv certificates delete $hex" >&2
    echo "      ykman --device $ser piv keys delete $hex" >&2
    exit 1
  fi
  echo "senv: ykman peut demander la clé de gestion (management key) ou le PIN..." >&2
  ykman --device "$ser" piv certificates delete "$hex" ||
    { echo "senv: échec de la suppression, clé conservée" >&2; exit 1; }
  ykman --device "$ser" piv keys delete "$hex" ||
    echo "senv: clé privée non effacée (YubiKey 5.7+ requise), mais plus utilisable par age" >&2
  echo "senv: clé '${name:-sans nom}' supprimée" >&2
  _senv_register "$cfg" "$id" "$rcp" >&2
)

# Sous-shell : umask local, pas d'effet sur le shell appelant.
# identity.txt : toutes les clés "toucher sans PIN" (déchiffrement).
# recipients.txt et main-identity.txt : la clé principale, seule à chiffrer :
# $4 si donnée, sinon la clé principale actuelle si elle est toujours sur la
# YubiKey, sinon la dernière clé post-quantique, sinon la dernière clé.
_senv_register() (
  cfg=$1 id=$2 rcp=$3 main=${4:-}
  umask 077
  mkdir -p "$cfg" || exit 1
  # L'identité ne contient pas de secret : seulement une référence
  # (numéro de série + slot) vers la clé privée stockée dans la YubiKey.
  # Seules les clés "toucher sans PIN" sont retenues, sinon age demanderait
  # le PIN pour les anciennes clés.
  all=$(age-plugin-yubikey --identity) || exit 1
  ids=$(printf '%s\n' "$all" | _senv_touch_only)
  if [ -z "$ids" ]; then
    echo "senv: aucune clé 'touch policy: always' + 'PIN policy: never' sur la YubiKey." >&2
    echo "      Créez-en une avec : senv create-new-encryption-key" >&2
    exit 1
  fi
  all=$(age-plugin-yubikey --list) || exit 1
  keys=$(printf '%s\n' "$all" | _senv_touch_only)

  if [ -z "$main" ]; then
    cur=$(grep '^age1' "$rcp" 2>/dev/null | head -n 1)
    if [ -n "$cur" ] && printf '%s\n' "$keys" | grep -qxF "$cur"; then
      main=$cur
    else
      main=$(printf '%s\n' "$keys" | _senv_pq_only | grep '^age1' | tail -n 1)
      [ -n "$main" ] || main=$(printf '%s\n' "$keys" | grep '^age1' | tail -n 1)
    fi
  fi
  blk=$(printf '%s\n' "$keys" | _senv_pick "$main")
  ser=$(printf '%s\n' "$blk" | grep 'Serial:')
  mid=$(printf '%s\n' "$ids" | _senv_pick "" "$ser")
  if [ -z "$blk" ] || [ -z "$mid" ]; then
    echo "senv: clé principale $main introuvable sur la YubiKey" >&2
    exit 1
  fi

  printf '%s\n' "$ids" > "$id" || exit 1
  printf '%s\n' "$mid" > "$cfg/main-identity.txt" || exit 1
  printf '%s\n' "$blk" > "$rcp" || exit 1
  echo "senv: identités      -> $id"
  echo "senv: clé principale -> $rcp ($main)"
)

# Vérifie que chaque ligne est vide, un commentaire ou 'NOM=...',
# avec ou sans préfixe 'export ' (comme un .env classique).
# Travaille sur une chaine en mémoire (pas de here-string : bash peut
# l'écrire dans un fichier temporaire).
_senv_validate() {
  local rest="$1"$'\n' l n=0 bad=0
  local re_skip='^[[:space:]]*(#.*)?$'
  local re_exp='^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*='
  while [ -n "$rest" ]; do
    l=${rest%%$'\n'*}
    rest=${rest#*$'\n'}
    n=$((n + 1))
    if [[ $l =~ $re_skip ]] || [[ $l =~ $re_exp ]]; then
      continue
    fi
    echo "senv: ligne $n invalide (attendu : NOM=valeur ou export NOM=valeur)" >&2
    bad=1
  done
  return $bad
}

# Chiffre un .env en clair, tel quel (avec ou sans 'export '). Le clair ne
# transite que par la mémoire et un pipe ; le .env d'origine peut ensuite
# être effacé. Sortie par défaut : <.env>.secure (.env.prod -> .env.prod.secure).
# Si le .env n'existe pas, crée un fichier chiffré vide (à remplir avec edit).
_senv_import() (
  src=$1 out=$2 rcp=$3
  umask 077
  [ -n "$out" ] || out="$src.secure"
  [ -r "$rcp" ] || { echo "senv: $rcp absent, lancez 'senv register'" >&2; exit 1; }
  if [ -e "$out" ]; then
    _senv_ask "$out existe déjà, écraser ?" n || { echo "senv: abandon" >&2; exit 1; }
  fi

  p=
  if [ -f "$src" ]; then
    p=$(tr -d '\r' < "$src") || exit 1
    _senv_validate "$p" || { echo "senv: $src non chiffré, corrigez-le" >&2; exit 1; }
  fi
  mkdir -p "$(dirname "$out")" || exit 1

  printf '%s\n' "$p" | age -R "$rcp" -o "$out.new" || {
    rm -f "$out.new"; echo "senv: échec du chiffrement" >&2; exit 1
  }
  mv -f "$out.new" "$out" || exit 1
  _senv_used "$(dirname "$rcp")" "$(_senv_main_key "$rcp")" "$out"

  if [ ! -f "$src" ]; then
    echo "senv: $src absent, $out créé vide ; 'senv edit $out' pour le remplir" >&2
    exit 0
  fi
  echo "senv: $src -> $out" >&2
  if _senv_ask "effacer $src (en clair) ?" n; then
    _senv_wipe "$src" && echo "senv: $src effacé" >&2
  else
    echo "senv: pensez à ne pas versionner $src (.gitignore)" >&2
  fi
)

# Historique local ($cfg/usage.txt, aucun secret), mis à jour à chaque
# déchiffrement et chiffrement réussi :
#   K|destinataire|date          dernière utilisation de la clé
#   F|destinataire|date|chemin   dernière clé connue pour ce fichier
# Sert à remove-encryption-key. Un échec d'écriture n'est jamais bloquant.
_senv_used() (
  cfg=$1 key=$2 f=$3
  [ -n "$key" ] && [ -d "$cfg" ] || exit 0
  umask 077
  u="$cfg/usage.txt"
  d=$(date '+%Y-%m-%d %H:%M')
  p="$(cd "$(dirname "$f")" 2>/dev/null && pwd -P)/$(basename "$f")"
  {
    [ -f "$u" ] && SENV_K=$key SENV_P=$p awk -F'|' '
      $1 == "K" && $2 == ENVIRON["SENV_K"] { next }
      $1 == "F" && substr($0, length($1 $2 $3) + 4) == ENVIRON["SENV_P"] { next }
      { print }' "$u"
    printf 'K|%s|%s\n' "$key" "$d"
    printf 'F|%s|%s|%s\n' "$key" "$d" "$p"
  } > "$u.new" 2>/dev/null && mv -f "$u.new" "$u" 2>/dev/null
  rm -f "$u.new"
  exit 0
)

# Fichiers encore présents dont la dernière clé connue dans l'historique $1
# est $2, un par ligne.
_senv_files_of() {
  local p
  SENV_K=$2 awk -F'|' '$1 == "F" && $2 == ENVIRON["SENV_K"] {
    print substr($0, length($1 $2 $3) + 4) }' "$1" 2>/dev/null |
  while IFS= read -r p; do
    [ -f "$p" ] && printf '%s\n' "$p"
  done
}

# Destinataire (age1...) de la clé principale, lu dans recipients.txt ($1).
_senv_main_key() {
  grep '^age1' "$1" 2>/dev/null | tr -d '\r' | head -n 1
}

# Destinataire (age1...) du bloc d'identité $1, retrouvé dans --list par
# sa ligne '# Serial: ..., Slot: ...' (--identity ne le donne pas toujours).
_senv_id_key() {
  local ser
  ser=$(printf '%s\n' "$1" | grep 'Serial:')
  age-plugin-yubikey --list 2>/dev/null | _senv_pick "" "$ser" |
    grep '^age1' | tr -d '\r' | head -n 1
}

# Déchiffre $1 sur la sortie standard en essayant une à une les clés du
# fichier d'identités $2 : age-plugin-yubikey écarte sans toucher ni PIN une
# clé qui ne correspond pas, on sait donc laquelle a servi (notée dans
# l'historique de $3). Retour : 0 ou 1.
_senv_dec_each() (
  f=$1 ids=$2 cfg=$3 i=0
  one=$(mktemp "$(_senv_tmpdir)/senv.XXXXXXXX") || exit 1
  trap 'rm -f "$one"' EXIT
  trap 'exit 130' INT TERM HUP
  while :; do
    i=$((i + 1))
    blk=$(SENV_N=$i awk '
      /^[[:space:]]*$/ { next }
      { blk = blk $0 "\n" }
      !/^#/ { if (++n == ENVIRON["SENV_N"] + 0) { printf "%s", blk; exit } blk = "" }' "$ids")
    [ -n "$blk" ] || break
    printf '%s\n' "$blk" > "$one" || exit 1
    { e=$(age -d -i "$one" "$f" 2>&1 >&3 3>&-); } 3>&1
    rc=$?
    case $e in *"no identity matched"*) continue ;; esac
    [ -n "$e" ] && printf '%s\n' "$e" >&2
    [ $rc -eq 0 ] || exit 1
    _senv_used "$cfg" "$(_senv_id_key "$blk")" "$f"
    exit 0
  done
  echo "senv: aucune clé de la YubiKey ne déchiffre $f" >&2
  exit 1
)

# Déchiffre $1 sur la sortie standard, d'abord avec la clé principale seule
# ($2/main-identity.txt), puis, si le fichier n'est pas chiffré pour elle,
# avec toutes les clés ($2/identity.txt). age-plugin-yubikey écarte une clé
# qui ne correspond pas sans demander de toucher.
# Retour : 0 (clé principale), 3 (autre clé, message affiché), 1 (échec).
# La sortie d'erreur de age est capturée (pas le clair, qui part sur le
# descripteur 3 = sortie standard) pour reconnaitre "no identity matched".
_senv_age_dec() {
  local f=$1 cfg=$2 m="$2/main-identity.txt" all="$2/identity.txt" e rc
  [ -r "$all" ] || { echo "senv: $all absent, lancez 'senv register'" >&2; return 1; }
  echo "senv: touchez la YubiKey..." >&2
  if [ ! -r "$m" ]; then
    echo "senv: clé principale non enregistrée, lancez 'senv register'" >&2
    _senv_dec_each "$f" "$all" "$cfg" || return 1
    return 0
  fi
  { e=$(age -d -i "$m" "$f" 2>&1 >&3 3>&-); } 3>&1
  rc=$?
  case $e in
    *"no identity matched"*) ;;
    *)
      [ -n "$e" ] && printf '%s\n' "$e" >&2
      [ $rc -eq 0 ] || return 1
      _senv_used "$cfg" "$(_senv_main_key "$cfg/recipients.txt")" "$f"
      return 0 ;;
  esac
  echo "senv: $f n'utilise pas la clé principale : ancienne clé, touchez à nouveau la YubiKey..." >&2
  _senv_dec_each "$f" "$all" "$cfg" || return 1
  return 3
}

# Rechiffre $1 avec la clé principale ($2) à partir du clair $3, en mémoire
# (builtin printf vers un pipe). Ancienne version gardée en $1.bak.
_senv_reencrypt() (
  f=$1 rcp=$2
  umask 077
  trap 'rm -f "$f.new"' EXIT
  trap 'exit 130' INT TERM HUP
  printf '%s\n' "$3" | age -R "$rcp" -o "$f.new" || {
    echo "senv: échec du rechiffrement, $f inchangé" >&2; exit 1
  }
  cp -f "$f" "$f.bak" && mv -f "$f.new" "$f" || exit 1
  echo "senv: $f rechiffré avec la clé principale (ancienne version : $f.bak)" >&2
  _senv_used "$(dirname "$rcp")" "$(_senv_main_key "$rcp")" "$f"
)

# Déchiffre un .env.secure vers un .env en clair (inverse de init).
# Sous-shell : umask et traps locaux. Écriture dans un .new puis mv,
# le .new est supprimé en cas d'échec ou d'interruption.
_senv_decode() (
  f=$1 out=$2 cfg=$3
  umask 077
  case $f in
    *?.secure) [ -n "$out" ] || out=${f%.secure} ;;
    *)         [ -n "$out" ] || out="$(dirname "$f")/.env" ;;
  esac
  [ -f "$f" ] || { echo "senv: $f introuvable" >&2; exit 1; }
  if [ -e "$out" ]; then
    _senv_ask "$out existe déjà, écraser ?" n || { echo "senv: abandon" >&2; exit 1; }
  fi

  trap 'rm -f "$out.new"' EXIT
  trap 'exit 130' INT TERM HUP
  _senv_age_dec "$f" "$cfg" > "$out.new"
  case $? in
    0) ;;
    3) echo "senv: pour le rechiffrer avec la clé principale : senv rotate $f" >&2 ;;
    *) echo "senv: échec du déchiffrement" >&2; exit 1 ;;
  esac
  mv -f "$out.new" "$out" || exit 1
  echo "senv: $f -> $out (en clair)" >&2
  echo "senv: pensez à ne pas versionner $out (.gitignore) ; 'senv init' pour rechiffrer" >&2
)

# load / set. Pas de sous-shell ici : les export doivent atteindre le shell courant.
# Le clair ne transite que par un pipe (substitution de commande) et la mémoire.
# Fichier qui n'est pas chiffré avec la clé principale : propose de le
# rechiffrer (oui par défaut), sans nouveau toucher.
_senv_set() {
  local _senv_f=$1 _senv_cfg=$2 _senv_rcp=$3 _senv_p _senv_rc
  [ -f "$_senv_f" ] || { echo "senv: $_senv_f introuvable" >&2; return 1; }

  _senv_p=$(_senv_age_dec "$_senv_f" "$_senv_cfg")
  _senv_rc=$?
  if [ $_senv_rc -eq 1 ]; then
    _senv_p=; echo "senv: échec du déchiffrement" >&2; return 1
  fi
  _senv_p=${_senv_p//$'\r'/}

  if ! _senv_validate "$_senv_p"; then
    _senv_p=; return 1
  fi
  _senv_load "$_senv_p"
  echo "senv: variables chargées" >&2
  if [ $_senv_rc -eq 3 ] && _senv_ask "rechiffrer $_senv_f avec la clé principale ?" o; then
    _senv_reencrypt "$_senv_f" "$_senv_rcp" "$_senv_p"
    _senv_rc=$?
  else
    _senv_rc=0
  fi
  _senv_p=
  return $_senv_rc
}

# Réduit la ligne validée _senv_l (variable de l'appelant) à 'NOM=valeur' :
# retire les espaces de tête et le préfixe 'export ' s'il est présent.
# Le motif exige un espace après 'export' : 'exportFOO=1' reste intact.
_senv_strip() {
  _senv_l=${_senv_l#"${_senv_l%%[![:space:]]*}"}
  case "$_senv_l" in
    export[[:space:]]*)
      _senv_l=${_senv_l#export}
      _senv_l=${_senv_l#"${_senv_l%%[![:space:]]*}"}
      ;;
  esac
}

# Charge des lignes 'NOM=valeur' (ou 'export NOM=valeur') déjà validées, façon
# dotenv : la valeur n'est jamais exécutée par le shell. Ni glob, ni découpage
# sur les espaces, ni $(...) ou `...` exécuté. Seules les références $NOM et
# ${NOM} sont remplacées (sans guillemets ou entre "..."), par une variable
# du shell ou définie plus haut dans le fichier.
#   NOM=a b c        -> "a b c" (commentaire ' # ...' en fin de ligne retiré)
#   NOM="a # b"      -> "a # b" (entre guillemets : pris tel quel)
#   NOM=$USER        -> valeur de USER (vide si non définie)
#   NOM="${A}_x"     -> valeur de A suivie de _x
#   NOM='a $b'       -> "a $b" (entre apostrophes : aucune substitution)
#   NOM="\$b"        -> "$b"
_senv_load() {
  local _senv_rest="$1"$'\n' _senv_l _senv_n _senv_v
  local _senv_re='^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*='
  while [ -n "$_senv_rest" ]; do
    _senv_l=${_senv_rest%%$'\n'*}
    _senv_rest=${_senv_rest#*$'\n'}
    [[ $_senv_l =~ $_senv_re ]] || continue
    _senv_strip
    _senv_n=${_senv_l%%=*}
    _senv_v=${_senv_l#*=}
    case "$_senv_v" in
      \"*) _senv_v=${_senv_v#\"}; _senv_v=${_senv_v%%\"*}; _senv_expand ;;
      \'*) _senv_v=${_senv_v#\'}; _senv_v=${_senv_v%%\'*} ;;
      *)
        _senv_v=${_senv_v%%[[:space:]]\#*}
        while [[ $_senv_v == *[[:space:]] ]]; do _senv_v=${_senv_v%?}; done
        _senv_expand
        ;;
    esac
    export "$_senv_n=$_senv_v"
  done
  _senv_l= _senv_v=
}

# Remplace dans _senv_v (variable de l'appelant) les références $NOM et
# ${NOM} par la valeur de la variable ; '\$' donne un '$' littéral. Tout
# autre '$' ($(...), $1, ${...} mal formé...) reste tel quel.
# Le seul eval lit une variable dont le nom est vérifié avant
# ([A-Za-z_][A-Za-z0-9_]*) : rien d'autre ne peut être exécuté.
_senv_expand() {
  local _senv_s=$_senv_v _senv_o= _senv_pre _senv_x _senv_in
  while :; do
    case "$_senv_s" in *'$'*) ;; *) break ;; esac
    _senv_pre=${_senv_s%%\$*}
    _senv_s=${_senv_s#*\$}
    case "$_senv_pre" in
      *\\) _senv_o=$_senv_o${_senv_pre%?}'$'; continue ;;
    esac
    _senv_o=$_senv_o$_senv_pre
    _senv_x=
    case "$_senv_s" in
      \{*\}*)
        _senv_in=${_senv_s#?}
        _senv_x=${_senv_in%%\}*}
        case "$_senv_x" in
          [A-Za-z_]*) case "$_senv_x" in *[!A-Za-z0-9_]*) _senv_x= ;; esac ;;
          *) _senv_x= ;;
        esac
        [ -n "$_senv_x" ] && _senv_s=${_senv_in#*\}} ;;
      [A-Za-z_]*)
        _senv_x=${_senv_s%%[!A-Za-z0-9_]*}
        _senv_s=${_senv_s#"$_senv_x"} ;;
    esac
    if [ -n "$_senv_x" ]; then
      eval "_senv_x=\${$_senv_x-}"
      _senv_o=$_senv_o$_senv_x
    else
      _senv_o=$_senv_o'$'
    fi
  done
  _senv_v=$_senv_o$_senv_s
}

# Comme load, sans sous-shell : les unset doivent atteindre le shell courant.
# Déchiffre le fichier pour connaitre les noms, puis supprime ces variables.
_senv_unset() {
  local _senv_f=$1 _senv_cfg=$2 _senv_p _senv_l _senv_n=0
  local _senv_re='^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*='
  [ -f "$_senv_f" ] || { echo "senv: $_senv_f introuvable" >&2; return 1; }

  _senv_p=$(_senv_age_dec "$_senv_f" "$_senv_cfg")
  case $? in
    0) ;;
    3) echo "senv: pour le rechiffrer avec la clé principale : senv rotate $_senv_f" >&2 ;;
    *) _senv_p=; echo "senv: échec du déchiffrement" >&2; return 1 ;;
  esac
  _senv_p=${_senv_p//$'\r'/}

  if ! _senv_validate "$_senv_p"; then
    _senv_p=; return 1
  fi
  _senv_p=$_senv_p$'\n'
  while [ -n "$_senv_p" ]; do
    _senv_l=${_senv_p%%$'\n'*}
    _senv_p=${_senv_p#*$'\n'}
    # Nom extrait sans BASH_REMATCH (absent de zsh) : la ligne est déjà
    # validée, il suffit de retirer espaces, 'export' et '=valeur'.
    if [[ $_senv_l =~ $_senv_re ]]; then
      _senv_strip
      unset "${_senv_l%%=*}"
      _senv_n=$((_senv_n + 1))
    fi
  done
  _senv_l=
  echo "senv: $_senv_n variable(s) supprimée(s)" >&2
}

_senv_tmpdir() {
  # Linux : /dev/shm est en RAM. Ailleurs : dossier temporaire utilisateur.
  if [ "$(uname -s)" = Linux ] && [ -d /dev/shm ] && [ -w /dev/shm ]; then
    echo /dev/shm
  else
    local d="${TMPDIR:-/tmp}"
    echo "${d%/}"
  fi
}

_senv_wipe() {
  [ -f "$1" ] || return 0
  if command -v shred >/dev/null 2>&1; then
    shred -u -z "$1" 2>/dev/null && return 0
  fi
  local sz
  sz=$(wc -c < "$1")
  dd if=/dev/zero of="$1" bs=1 count=$((sz)) conv=notrunc 2>/dev/null
  rm -f "$1"
}

# edit, puis chargement des variables dans le shell courant si l'utilisateur
# le demande. Pas de sous-shell ici : les export doivent atteindre le shell.
# _senv_edit envoie le clair édité sur le descripteur 3, un pipe capturé ici
# en mémoire (comme load) : la YubiKey n'est touchée qu'une fois, au
# déchiffrement, et le clair ne repasse pas par le disque. Sa sortie standard
# est renvoyée vers stderr pour que vim garde le terminal.
# Exécuté en script (bash senv.sh edit), le chargement n'aurait pas d'effet :
# il n'est pas proposé.
_senv_edit_load() {
  local _senv_p _senv_rc
  if [ -n "$_senv_main" ]; then
    _senv_edit "$1" "$2" "$3"
    return
  fi
  _senv_p=$(_senv_edit "$1" "$2" "$3" load 3>&1 >&2)
  _senv_rc=$?
  if [ $_senv_rc -eq 0 ] && [ -n "$_senv_p" ]; then
    if _senv_validate "$_senv_p"; then
      _senv_load "$_senv_p"
      echo "senv: variables chargées" >&2
    else
      _senv_rc=1
    fi
  fi
  _senv_p=
  return $_senv_rc
}

# Sous-shell : le trap EXIT supprime le temporaire quoi qu'il arrive
# (fin normale, erreur, Ctrl-C), sans toucher aux traps du shell appelant.
# $4 = load : propose à la fin d'envoyer le clair sur le descripteur 3
# (voir _senv_edit_load). vim et age ne reçoivent pas ce descripteur.
# Un fichier qui n'utilise pas la clé principale est rechiffré avec elle,
# même sans changement.
_senv_edit() (
  f=$1 cfg=$2 rcp=$3 load=${4:-} other=
  umask 077
  [ -r "$rcp" ] || { echo "senv: $rcp absent, lancez 'senv register'" >&2; exit 1; }

  tmp=$(mktemp "$(_senv_tmpdir)/senv.XXXXXXXX") || exit 1
  trap '_senv_wipe "$tmp"' EXIT
  trap 'exit 130' INT TERM HUP

  if [ -f "$f" ]; then
    _senv_age_dec "$f" "$cfg" > "$tmp" 3>&-
    case $? in
      0) ;;
      3) other=1 ;;
      *) echo "senv: échec du déchiffrement" >&2; exit 1 ;;
    esac
  fi
  before=$(cksum < "$tmp")

  while :; do
    # -n : pas de swap, -i NONE : pas de viminfo, ni backup ni undo sur disque
    vim -n -i NONE \
      --cmd 'set noswapfile nobackup nowritebackup noundofile viminfo=' \
      -c 'set filetype=sh' "$tmp" 3>&- || exit 1
    _senv_validate "$(tr -d '\r' < "$tmp")" && break
    _senv_ask "rééditer (o) ou abandonner sans enregistrer (n) ?" o n ||
      { echo "senv: abandon" >&2; exit 1; }
  done

  if [ -f "$f" ] && [ -z "$other" ] && [ "$(cksum < "$tmp")" = "$before" ]; then
    echo "senv: aucun changement" >&2
  else
    age -R "$rcp" -o "$f.new" "$tmp" 3>&- || {
      rm -f "$f.new"; echo "senv: échec du chiffrement" >&2; exit 1
    }
    [ -f "$f" ] && cp -f "$f" "$f.bak"
    mv -f "$f.new" "$f" || exit 1
    echo "senv: $f rechiffré (ancienne version : $f.bak)" >&2
    _senv_used "$cfg" "$(_senv_main_key "$rcp")" "$f" 3>&-
  fi

  if [ -n "$load" ] && _senv_ask "charger les variables dans le shell courant ?" o; then
    tr -d '\r' < "$tmp" >&3 || exit 1
  fi
  exit 0
)

# rotate / rekey : rechiffre un fichier avec la clé principale en le
# déchiffrant avec toutes les clés de la YubiKey (y compris une ancienne clé
# avec PIN). Le clair ne transite que par un pipe. Les clés sont essayées
# une à une pour noter dans l'historique celle qui déchiffrait le fichier.
_senv_rekey() (
  f=$1 cfg=$2 rcp=$3
  umask 077
  set -o pipefail
  [ -f "$f" ] || { echo "senv: $f introuvable" >&2; exit 1; }
  [ -r "$rcp" ] || { echo "senv: $rcp absent, lancez 'senv register'" >&2; exit 1; }

  all=$(mktemp "$(_senv_tmpdir)/senv.XXXXXXXX") || exit 1
  trap 'rm -f "$all" "$f.new"' EXIT
  trap 'exit 130' INT TERM HUP
  age-plugin-yubikey --identity > "$all" || exit 1

  echo "senv: PIN éventuel (ancienne clé), puis touchez la YubiKey..." >&2
  _senv_dec_each "$f" "$all" "$cfg" | age -R "$rcp" -o "$f.new" || {
    echo "senv: échec du rechiffrement" >&2; exit 1
  }
  cp -f "$f" "$f.bak"
  mv -f "$f.new" "$f" || exit 1
  echo "senv: $f rechiffré avec la clé principale (ancienne version : $f.bak)" >&2
  _senv_used "$cfg" "$(_senv_main_key "$rcp")" "$f"
)

# Autocomplétion bash : commandes, puis fichiers (.env.secure et dossiers
# en priorité pour decode, load, set, unset, edit, rotate, rekey).
_senv_bash_complete() {
  local cur=${COMP_WORDS[COMP_CWORD]} IFS=$' \t\n'
  COMPREPLY=()
  case "$COMP_CWORD:${COMP_WORDS[1]}" in
    1:*)
      COMPREPLY=($(compgen -W "$_SENV_CMDS" -- "$cur")) ;;
    2:decode|2:load|2:set|2:unset|2:edit|2:rotate|2:rekey)
      IFS=$'\n'
      COMPREPLY=($(compgen -d -- "$cur"; compgen -f -X '!*.secure' -- "$cur"))
      [ ${#COMPREPLY[@]} -eq 0 ] && COMPREPLY=($(compgen -f -- "$cur")) ;;
    2:init|3:init|3:decode)
      IFS=$'\n'
      COMPREPLY=($(compgen -f -- "$cur")) ;;
  esac
}

# Autocomplétion zsh (compsys) : commandes avec description, puis fichiers.
# _files essaie d'abord le motif, puis tous les fichiers si rien ne correspond.
_senv_zsh_complete() {
  local -a cmds
  cmds=(
    'setup:installation, shell, dépendances, clé YubiKey'
    'create-new-encryption-key:nouvelle clé post-quantique, devient la clé principale'
    'setup-key:alias de create-new-encryption-key'
    'remove-encryption-key:liste les clés et supprime celle choisie'
    'register:enregistre l'\''identité et le destinataire'
    'init:chiffre un .env en clair'
    'decode:déchiffre vers un .env en clair'
    'load:charge les variables dans le shell courant'
    'set:charge les variables dans le shell courant (alias de load)'
    'unset:supprime ces variables du shell courant'
    'edit:édite dans vim, rechiffre, propose de charger'
    'rotate:rechiffre le fichier avec la clé principale'
    'rekey:alias de rotate'
    'version:affiche la version'
    'help:aide'
  )
  if (( CURRENT == 2 )); then
    _describe -t commands 'commande senv' cmds
    return
  fi
  case "$words[2]" in
    load|set|unset|edit|rotate|rekey) (( CURRENT == 3 )) && _files -g '*.secure(D)' ;;
    decode)
      if (( CURRENT == 3 )); then _files -g '*.secure(D)'
      elif (( CURRENT == 4 )); then _files; fi ;;
    init) (( CURRENT <= 4 )) && _files ;;
  esac
}

# Enregistrement de l'autocomplétion, seulement quand le fichier est sourcé.
# zsh : si compinit n'est pas encore chargé (senv sourcé avant oh-my-zsh,
# par exemple), enregistrement différé au premier prompt.
if [ -z "$_senv_main" ]; then
  if [ -n "${ZSH_VERSION:-}" ]; then
    if (( ${+functions[compdef]} )); then
      compdef _senv_zsh_complete senv
    else
      _senv_compdef() {
        precmd_functions=(${precmd_functions:#_senv_compdef})
        (( ${+functions[compdef]} )) && compdef _senv_zsh_complete senv
      }
      precmd_functions+=(_senv_compdef)
    fi
  elif [ -n "${BASH_VERSION:-}" ]; then
    complete -o filenames -F _senv_bash_complete senv
  fi
fi

# Exécuté directement (bash senv.sh ...) plutôt que sourcé : utile pour setup.
if [ -n "$_senv_main" ]; then
  case "${1:-}" in
    load|set|unset)
      echo "senv: $1 doit être lancé depuis le shell (fonction senv), pas en script" >&2
      exit 1 ;;
  esac
  senv "$@"
  exit $?
fi
