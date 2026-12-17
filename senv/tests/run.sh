#!/usr/bin/env bash
# Tests de non-régression de senv.sh.
#
# usage: tests/run.sh [-v] [-k motif] [shell...]
#     -v          affiche stdout/stderr des tests en échec
#     -k motif    ne lance que les tests dont le nom contient motif
#     shell...    shells à tester (défaut : bash et zsh s'ils sont présents)
#
# Aucune YubiKey ni aucun vrai age n'est nécessaire : tests/fake-bin fournit
# de faux age, age-plugin-yubikey et vim. Chaque test tourne dans un dossier
# temporaire neuf (HOME, SENV_DIR, TMPDIR, dossier de travail) avec un
# environnement vide (env -i).
#
# Compatible bash 3.2 (macOS).

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
SRC=$ROOT/senv.sh
FAKEBIN=$ROOT/tests/fake-bin
VERBOSE= FILTER= SHELLS=

while [ $# -gt 0 ]; do
  case $1 in
    -v) VERBOSE=1 ;;
    -k) FILTER=$2; shift ;;
    -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) SHELLS="$SHELLS $1" ;;
  esac
  shift
done
if [ -z "$SHELLS" ]; then
  for s in bash zsh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
fi

PASS=0 FAIL=0 FAILED_TESTS=
OS=$(uname -s)

# ---------------------------------------------------------------------------
# Bac à sable et exécution

new_sandbox() {
  T=$(mktemp -d "${TMPDIR:-/tmp}/senv-test.XXXXXX")
  H=$T/home W=$T/work CFG=$T/home/.config/senv
  mkdir -p "$H" "$W" "$T/tmp" "$T/log"
  printf 'touch\npin\n' > "$T/yk_keys"
  TPATH=$FAKEBIN:/usr/bin:/bin
  TSHELL=/bin/sh
  IN=
}

# Exécute une commande dans le bac à sable. Les arguments VAR=valeur en tête
# s'ajoutent à l'environnement. Entrée standard : $IN. Résultats : RC, OUT, ERR.
rawx() {
  local envv=()
  while [ $# -gt 0 ]; do
    case $1 in *=*) envv[${#envv[@]}]=$1; shift ;; *) break ;; esac
  done
  ( cd "$W" && printf '%s' "$IN" | env -i \
      HOME="$H" PATH="$TPATH" SENV_DIR="$CFG" TMPDIR="$T/tmp" \
      LANG="${LANG:-C}" SHELL="$TSHELL" TERM=dumb \
      FAKE_YK_STATE="$T/yk_keys" FAKE_LOG="$T/log" \
      ${envv[0]+"${envv[@]}"} "$@" ) > "$T/out" 2> "$T/err"
  RC=$?
  OUT=$(cat "$T/out")
  ERR=$(cat "$T/err")
}

# Source senv.sh dans le shell testé puis exécute le code donné.
#     sx [VAR=valeur...] 'code'
sx() {
  local envv=()
  while [ $# -gt 1 ]; do envv[${#envv[@]}]=$1; shift; done
  rawx ${envv[0]+"${envv[@]}"} "$SHBIN" $SHFLAGS -c ". '$SRC'; $1"
}

# senv.sh exécuté comme un script : $SHBIN senv.sh args...
sxs() { rawx "$SHBIN" $SHFLAGS "$SRC" "$@"; }

# ---------------------------------------------------------------------------
# Faux chiffrement (identique à tests/fake-bin/age)

rot() { tr 'A-Za-z0-9' 'N-ZA-Mn-za-m5-90-4'; }

# mk_secure fichier contenu [clé]   (clé : touch, pin...)
mk_secure() {
  mkdir -p "$(dirname "$1")"
  local k=${3:-touch} r st=piv-p256
  case $k in pq*) r=age1tagpq1$k st=mlkem768p256tag ;; *) r=age1yubikey$k ;; esac
  { printf 'age-encryption.org/v1\n-> %s %s\n--- fake\n' "$st" "$r"; printf '%s' "$2" | rot; } > "$1"
}

# Contenu en clair d'un fichier chiffré
dec_secure() { sed 1,3d "$1" | rot; }

# Identité et destinataire déjà enregistrés (clé toucher sans PIN)
prep_keys() {
  mkdir -p "$CFG"
  echo AGE-PLUGIN-YUBIKEY-1TOUCH > "$CFG/identity.txt"
  echo age1yubikeytouch > "$CFG/recipients.txt"
  echo AGE-PLUGIN-YUBIKEY-1TOUCH > "$CFG/main-identity.txt"
}

# ---------------------------------------------------------------------------
# Assertions

_fail() {
  FAIL=$((FAIL + 1))
  FAILED_TESTS="$FAILED_TESTS
  [$SHNAME] $CUR"
  printf '  \033[31mFAIL\033[0m [%s] %s : %s\n' "$SHNAME" "$CUR" "$1"
  [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/        /'
  if [ -n "$VERBOSE" ]; then
    printf '        --- rc=%s stdout:\n%s\n        --- stderr:\n%s\n' "$RC" "$OUT" "$ERR" | sed 's/^/        /'
  fi
}
_ok() { PASS=$((PASS + 1)); }

assert_rc() {
  [ "$RC" = "$1" ] && _ok || _fail "${2:-code retour}" "attendu rc=$1, obtenu rc=$RC"
}
assert_eq() {
  [ "$1" = "$2" ] && _ok || _fail "$3" "attendu : [$2]
obtenu  : [$1]"
}
assert_has() {
  case $1 in *"$2"*) _ok ;; *) _fail "$3" "[$2] absent de : [$1]" ;; esac
}
assert_not_has() {
  case $1 in *"$2"*) _fail "$3" "[$2] présent dans : [$1]" ;; *) _ok ;; esac
}
assert_file()   { [ -f "$1" ] && _ok || _fail "${2:-fichier présent}" "$1 absent"; }
assert_nofile() { [ ! -e "$1" ] && _ok || _fail "${2:-fichier absent}" "$1 présent"; }
assert_mode() {
  local m
  m=$(ls -ld "$1" 2>/dev/null | cut -c1-10)
  [ "$m" = "$2" ] && _ok || _fail "${3:-droits de $1}" "attendu $2, obtenu $m"
}
assert_same_file() {
  cmp -s "$1" "$2" && _ok || _fail "$3" "$1 et $2 diffèrent"
}

# ---------------------------------------------------------------------------
# Tests statiques (une seule fois, indépendants du shell)

s_syntax() {
  local s
  for s in bash zsh; do
    command -v $s >/dev/null 2>&1 || continue
    $s -n "$SRC" 2>"$T/err" && _ok || _fail "$s -n" "$(cat "$T/err")"
  done
  for s in "$FAKEBIN"/*; do
    sh -n "$s" && _ok || _fail "sh -n $s"
  done
}

s_version_consistency() {
  local v h
  v=$(sed -n 's/^SENV_VERSION=//p' "$SRC")
  h=$(sed -n 's/^# Version \([0-9][0-9.]*\)$/\1/p' "$SRC")
  assert_eq "$h" "$v" "version de l'en-tête = SENV_VERSION"
}

s_commands_documented() {
  local cmds c
  cmds=$(sed -n 's/^_SENV_CMDS="\(.*\)"/\1/p' "$SRC")
  [ -n "$cmds" ] && _ok || _fail "_SENV_CMDS introuvable"
  for c in $cmds; do
    grep -q "^#     senv $c\b" "$SRC" && _ok || _fail "commande '$c' absente de l'en-tête"
    grep -q "^  $c\b" "$SRC" && _ok || _fail "commande '$c' absente de l'aide"
    grep -q "^    '$c:" "$SRC" && _ok || _fail "commande '$c' absente de l'autocomplétion zsh"
  done
}

# ---------------------------------------------------------------------------
# Tests par shell

t_version_help() {
  local v
  v=$(sed -n 's/^SENV_VERSION=//p' "$SRC")
  sx 'senv version'
  assert_rc 0
  assert_has "$ERR" "senv: version $v" "version affichée"
  sx 'senv help'
  assert_rc 0
  assert_has "$ERR" "usage: senv" "aide"
  sx 'senv'
  assert_rc 0
  assert_has "$ERR" "usage: senv" "aide sans argument"
  sx 'senv nimporte'
  assert_rc 2
  assert_has "$ERR" "commande inconnue : nimporte" "commande inconnue"
}

t_all_commands_dispatched() {
  local c
  sx 'echo "$_SENV_CMDS"'
  for c in $OUT; do
    sx FAKE_YK_ABSENT=1 "senv $c"
    assert_not_has "$ERR" "commande inconnue" "senv $c reconnue"
  done
}

t_missing_deps() {
  local b
  mkdir -p "$T/minbin"
  ln -s "$FAKEBIN/vim" "$FAKEBIN/age-plugin-yubikey" "$T/minbin/"
  for b in uname cat dirname basename; do ln -s "$(command -v $b)" "$T/minbin/"; done
  TPATH=$T/minbin
  sx 'senv load'
  assert_rc 1
  assert_has "$ERR" "'age' introuvable" "age manquant signalé"
  assert_not_has "$ERR" "'vim' introuvable" "vim présent"
}

t_register() {
  sx 'senv register'
  assert_rc 0
  assert_eq "$(grep -v '^#' "$CFG/identity.txt" | grep .)" "AGE-PLUGIN-YUBIKEY-1TOUCH" \
    "identité : seulement la clé toucher sans PIN"
  assert_eq "$(grep -v '^#' "$CFG/recipients.txt" | grep .)" "age1yubikeytouch" \
    "destinataire : seulement la clé toucher sans PIN"
  assert_mode "$CFG/identity.txt" "-rw-------"
  assert_mode "$CFG/recipients.txt" "-rw-------"
  assert_mode "$CFG" "drwx------"
}

t_register_no_touch_key() {
  echo pin > "$T/yk_keys"
  sx 'senv register'
  assert_rc 1
  assert_has "$ERR" "aucune clé" "clé PIN seule refusée"
  assert_nofile "$CFG/identity.txt"
}

t_register_no_yubikey() {
  sx FAKE_YK_ABSENT=1 'senv register'
  assert_rc 1
  assert_nofile "$CFG/identity.txt"
}

t_setup_key() {
  IN=$'o\n'
  sx 'senv setup-key'
  assert_rc 0
  assert_has "$(cat "$T/log/yk.log")" "--type tagpq --name senv-" "clé PQ"
  assert_has "$(cat "$T/log/yk.log")" "--touch-policy always --pin-policy never" "politiques de la clé"
  assert_has "$(cat "$T/yk_keys")" "pq3" "clé PQ créée"
  assert_has "$(cat "$CFG/identity.txt")" "AGE-PLUGIN-YUBIKEY-1PQ3" "register après création"
}

t_setup_key_abort() {
  IN=$'n\n'
  sx 'senv setup-key'
  assert_rc 1
  assert_has "$ERR" "abandon"
  assert_eq "$(cat "$T/yk_keys")" $'touch\npin' "aucune clé créée"
}

t_setup_key_fail() {
  IN=$'o\n'
  sx FAKE_YK_GEN_FAIL=1 'senv setup-key'
  assert_rc 1
  assert_has "$ERR" "change-management-key" "conseil clé de gestion"
}

t_init() {
  prep_keys
  printf '# commentaire\nexport A=s3cr3t-value\nB=deux\n\n' > .env.tmp
  mv .env.tmp "$W/.env"
  IN=$'n\n'
  sx 'senv init'
  assert_rc 0
  assert_file "$W/.env.secure"
  assert_mode "$W/.env.secure" "-rw-------"
  assert_not_has "$(cat "$W/.env.secure")" "s3cr3t" "pas de clair dans le chiffré"
  assert_eq "$(dec_secure "$W/.env.secure")" "$(cat "$W/.env")" "contenu chiffré = .env"
  assert_file "$W/.env" ".env conservé (réponse n)"
  assert_has "$ERR" ".gitignore" "rappel .gitignore"
  assert_nofile "$W/.env.secure.new"
}

t_init_wipe() {
  prep_keys
  printf 'A=1\n' > "$W/.env"
  IN=$'o\n'
  sx 'senv init'
  assert_rc 0
  assert_nofile "$W/.env" ".env effacé (réponse o)"
  assert_eq "$(dec_secure "$W/.env.secure")" "A=1" "contenu"
}

t_init_overwrite() {
  prep_keys
  printf 'A=1\n' > "$W/.env"
  echo OLD > "$W/.env.secure"
  IN=$'n\n'
  sx 'senv init'
  assert_rc 1
  assert_eq "$(cat "$W/.env.secure")" "OLD" "non écrasé (réponse n)"
  IN=$'o\nn\n'
  sx 'senv init'
  assert_rc 0
  assert_eq "$(dec_secure "$W/.env.secure")" "A=1" "écrasé (réponse o)"
}

t_init_invalid() {
  prep_keys
  printf 'A=1\noops pas valide\n1A=2\n' > "$W/.env"
  sx 'senv init'
  assert_rc 1
  assert_has "$ERR" "ligne 2 invalide" "ligne 2 signalée"
  assert_has "$ERR" "ligne 3 invalide" "ligne 3 signalée"
  assert_nofile "$W/.env.secure"
  assert_nofile "$W/.env.secure.new"
}

t_init_paths_crlf() {
  prep_keys
  mkdir -p "$W/sub" "$W/out"
  printf 'A=1\r\nB=2\r\n' > "$W/sub/prod.env"
  sx 'senv init sub/prod.env'
  assert_rc 0
  assert_file "$W/sub/prod.env.secure" "sortie : <.env>.secure"
  assert_eq "$(dec_secure "$W/sub/prod.env.secure")" $'A=1\nB=2' "CR retirés"
  sx 'senv init sub/prod.env out/x.secure'
  assert_rc 0
  assert_file "$W/out/x.secure" "sortie explicite"
}

t_init_env_prod() {
  prep_keys
  printf 'A=prod\n' > "$W/.env.prod"
  IN=$'n\n'
  sx 'senv init .env.prod'
  assert_rc 0
  assert_file "$W/.env.prod.secure"
  assert_nofile "$W/.env.secure"
  assert_eq "$(dec_secure "$W/.env.prod.secure")" "A=prod" "contenu"
  rm -f "$W/.env.prod"
  sx 'senv decode .env.prod.secure'
  assert_rc 0
  assert_eq "$(cat "$W/.env.prod")" "A=prod" "decode -> .env.prod"
}

t_init_missing() {
  prep_keys
  sx 'senv init'
  assert_rc 0
  assert_file "$W/.env.secure" "créé sans .env"
  assert_mode "$W/.env.secure" "-rw-------"
  assert_nofile "$W/.env"
  assert_eq "$(dec_secure "$W/.env.secure")" "" "vide"
  assert_has "$ERR" "senv edit" "conseil edit"
  sx 'senv init sub/.env.staging'
  assert_rc 0
  assert_file "$W/sub/.env.staging.secure" "dossier créé"
}

t_init_errors() {
  printf 'A=1\n' > "$W/.env"
  sx 'senv init'
  assert_rc 1
  assert_has "$ERR" "lancez 'senv register'" "destinataire absent"
}

t_decode() {
  prep_keys
  mk_secure "$W/.env.secure" $'export A=1\nB="deux trois"\n'
  sx 'senv decode'
  assert_rc 0
  assert_eq "$(cat "$W/.env")" $'export A=1\nB="deux trois"' ".env en clair"
  assert_mode "$W/.env" "-rw-------"
  assert_nofile "$W/.env.new"
  assert_has "$ERR" ".gitignore" "rappel .gitignore"
  sx 'echo "[${A-}]"'
  assert_eq "$OUT" "[]" "decode ne charge pas les variables"
}

t_decode_paths() {
  prep_keys
  mk_secure "$W/sub/.env.secure" $'A=1\n'
  mk_secure "$W/x.secure" $'B=2\n'
  sx 'senv decode sub/.env.secure'
  assert_rc 0
  assert_eq "$(cat "$W/sub/.env")" "A=1" ".env à côté du chiffré"
  assert_nofile "$W/.env"
  sx 'senv decode x.secure out.env'
  assert_rc 0
  assert_eq "$(cat "$W/out.env")" "B=2" "sortie explicite"
}

t_decode_overwrite() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=new\n'
  echo A=old > "$W/.env"
  IN=$'n\n'
  sx 'senv decode'
  assert_rc 1
  assert_eq "$(cat "$W/.env")" "A=old" "non écrasé (réponse n)"
  IN=$'o\n'
  sx 'senv decode'
  assert_rc 0
  assert_eq "$(cat "$W/.env")" "A=new" "écrasé (réponse o)"
}

t_decode_failures() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n' pin
  sx 'senv decode'
  assert_rc 1
  assert_has "$ERR" "échec du déchiffrement" "mauvaise clé"
  assert_nofile "$W/.env"
  assert_nofile "$W/.env.new"
  mk_secure "$W/.env.secure" $'A=1\n'
  sx FAKE_AGE_FAIL=partial 'senv decode'
  assert_rc 1
  assert_nofile "$W/.env" "pas de .env après échec"
  assert_nofile "$W/.env.new" "sortie partielle supprimée"
  sx 'senv decode absent.secure'
  assert_rc 1
  assert_has "$ERR" "absent.secure introuvable"
  rm -f "$CFG/identity.txt"
  sx 'senv decode'
  assert_rc 1
  assert_has "$ERR" "lancez 'senv register'" "identité absente"
}

# Cas de lecture façon dotenv : valeurs prises littéralement, jamais interprétées.
LOAD_CONTENT='# commentaire
A=a b c # fin de ligne
B="a # b" # c
C='"'"'a $b'"'"'
export D=1
   export   E=x
exportF=2
G=x=y
H=$(touch pwned)
I=*
J=
K=trailing
L=a#b
M=`touch pwned2`
N=${HOME}
Q=$D-$E
R="${D}_${UNDEF}_$exportF"
S="\$D \${E}"
U=$1 ${D x} $ $(D)
O="sans fin
P=crlf'$'\r''

'
LOAD_PRINT='printf "<%s>\n" "$A" "$B" "$C" "$D" "$E" "$exportF" "$G" "$H" "$I" "${J-unset}" "$K" "$L" "$M" "$N" "$O" "$P" "$Q" "$R" "$S" "$U"'
LOAD_EXPECTED='<a b c>
<a # b>
<a $b>
<1>
<x>
<2>
<x=y>
<$(touch pwned)>
<*>
<>
<trailing>
<a#b>
<`touch pwned2`>
<@HOME@>
<sans fin>
<crlf>
<1-x>
<1__2>
<$D ${E}>
<$1 ${D x} $ $(D)>'

t_load() {
  prep_keys
  mk_secure "$W/.env.secure" "$LOAD_CONTENT"
  touch "$W/fichier1" "$W/fichier2"
  sx "senv load && $LOAD_PRINT"
  assert_rc 0
  assert_eq "$OUT" "${LOAD_EXPECTED/@HOME@/$H}" "valeurs chargées"
  assert_has "$ERR" "variables chargées"
  assert_nofile "$W/pwned" "\$(...) non exécuté"
  assert_nofile "$W/pwned2" "\`...\` non exécuté"
}

# Cas signalé : une variable réutilise celle définie juste avant.
t_load_reference() {
  prep_keys
  mk_secure "$W/.env.secure" 'export GITLAB_USERNAME="emmanuel.chaffraix"
export GITLAB_USER=$GITLAB_USERNAME
export GITLAB_URL="https://${GITLAB_USER}@gitlab.com"
'
  sx 'senv load && printf "%s\n" "$GITLAB_USER" "$GITLAB_URL"'
  assert_rc 0
  assert_eq "$OUT" $'emmanuel.chaffraix\nhttps://emmanuel.chaffraix@gitlab.com' "référence à une variable précédente"
  mk_secure "$W/.env.secure" $'A=$X\n'
  sx 'X=depuis-le-shell; senv load && echo "$A"'
  assert_eq "$OUT" "depuis-le-shell" "référence à une variable du shell"
  mk_secure "$W/.env.secure" $'A=$(touch pwned)$HOME\nB="`touch pwned2`"\n'
  sx 'senv load && echo "$A"'
  assert_eq "$OUT" "\$(touch pwned)$H" "substitution de commande jamais exécutée"
  assert_nofile "$W/pwned"
  assert_nofile "$W/pwned2"
}

t_set_alias() {
  prep_keys
  mk_secure "$W/.env.secure" "$LOAD_CONTENT"
  sx "senv set && $LOAD_PRINT"
  assert_rc 0
  assert_eq "$OUT" "${LOAD_EXPECTED/@HOME@/$H}" "set = load"
}

t_load_exported_and_clean() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\nexport B=2\n'
  sx 'senv load && sh -c '\''echo "$A-$B"'\'' && echo "[${_senv_p-}${_senv_l-}${_senv_v-}${_senv_rest-}${_senv_f-}${_senv_n-}]"'
  assert_rc 0
  assert_eq "$OUT" $'1-2\n[]' "variables exportées, internes non visibles"
}

t_load_path() {
  prep_keys
  mk_secure "$W/api/.env.secure" $'A=api\n'
  sx 'senv load api/.env.secure && echo "$A"'
  assert_rc 0
  assert_eq "$OUT" "api" "fichier en paramètre"
}

t_load_invalid() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\nrm -rf /\n'
  sx 'senv load; echo "rc=$? [${A-}]"'
  assert_eq "$OUT" "rc=1 []" "rien n'est chargé si une ligne est invalide"
  assert_has "$ERR" "ligne 2 invalide"
}

t_load_wrong_key() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n' pin
  sx 'senv load; echo "rc=$? [${A-}]"'
  assert_eq "$OUT" "rc=1 []" "mauvaise clé"
  assert_has "$ERR" "échec du déchiffrement"
}

t_unset() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\nexport B=2\n  C=3\n# D=4\n'
  sx 'OTHER=garde; D=reste; senv load && senv unset && echo "[${A-}${B-}${C-}] $OTHER $D"'
  assert_rc 0
  assert_eq "$OUT" "[] garde reste" "variables supprimées, les autres intactes"
  assert_has "$ERR" "3 variable(s) supprimée(s)"
}

t_edit_new() {
  prep_keys
  sx FAKE_VIM='printf "A=1\n" > "$1"' 'senv edit'
  assert_rc 0
  assert_eq "$(dec_secure "$W/.env.secure")" "A=1" "fichier créé"
  assert_nofile "$W/.env.secure.bak"
  assert_has "$(cat "$T/log/vim.log")" "-n -i NONE" "vim sans swap ni viminfo"
  assert_has "$(cat "$T/log/vim.log")" "noswapfile nobackup nowritebackup noundofile" "vim sans fichiers annexes"
}

t_edit_modify() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n'
  cp "$W/.env.secure" "$T/orig"
  sx FAKE_VIM='printf "A=2\n" > "$1"' 'senv edit'
  assert_rc 0
  assert_eq "$(cat "$T/log/vim.seen.1")" "A=1" "vim reçoit le clair"
  assert_eq "$(dec_secure "$W/.env.secure")" "A=2" "fichier rechiffré"
  assert_same_file "$W/.env.secure.bak" "$T/orig" "sauvegarde .bak"
  assert_eq "$(ls "$T/tmp" "$(_tmpdir_expected)" 2>/dev/null | grep -c '^senv\.')" "0" "temporaire supprimé"
}

t_edit_unchanged() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n'
  cp "$W/.env.secure" "$T/orig"
  sx 'senv edit'
  assert_rc 0
  assert_has "$ERR" "aucun changement"
  assert_same_file "$W/.env.secure" "$T/orig" "fichier inchangé"
  assert_nofile "$W/.env.secure.bak"
}

t_edit_invalid_abort() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n'
  cp "$W/.env.secure" "$T/orig"
  IN=$'n\n'
  sx FAKE_VIM='printf "pas valide\n" > "$1"' 'senv edit'
  assert_rc 1
  assert_has "$ERR" "ligne 1 invalide"
  assert_same_file "$W/.env.secure" "$T/orig" "fichier inchangé après abandon"
  assert_nofile "$W/.env.secure.bak"
}

t_edit_invalid_retry() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n'
  IN=$'o\n'
  sx FAKE_VIM='if [ "$2" = 1 ]; then echo "pas valide" > "$1"; else echo "A=3" > "$1"; fi' 'senv edit'
  assert_rc 0
  assert_eq "$(cat "$T/log/vim.count")" "2" "vim relancé"
  assert_eq "$(cat "$T/log/vim.seen.2")" "pas valide" "réédition du même contenu"
  assert_eq "$(dec_secure "$W/.env.secure")" "A=3" "contenu final"
}

t_edit_load() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n'
  IN=$'oui\n'
  sx FAKE_VIM='printf "export A=2\nB=\"x y\"\n" > "$1"' 'senv edit; echo "rc=$? A=$A B=$B"'
  assert_eq "$OUT" "rc=0 A=2 B=x y" "variables chargées après edit (réponse oui)"
  assert_eq "$(dec_secure "$W/.env.secure")" $'export A=2\nB="x y"' "fichier rechiffré"
  assert_eq "$(grep -c 'dec=1' "$T/log/age.log")" "1" "un seul déchiffrement (un seul toucher)"
  assert_not_has "$(cat "$T/log/vim.log")" "rc=" "sortie de vim non capturée"
}
t_edit_load_no() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n'
  IN=$'Non\n'
  sx FAKE_VIM='printf "A=2\n" > "$1"' 'senv edit; echo "rc=$? A=${A-absent}"'
  assert_eq "$OUT" "rc=0 A=absent" "rien chargé (réponse Non)"
  assert_eq "$(dec_secure "$W/.env.secure")" "A=2" "fichier rechiffré quand même"
}
t_edit_load_unchanged() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n'
  IN=$'\n'
  sx 'senv edit; echo "A=$A"'
  assert_has "$ERR" "aucun changement"
  assert_eq "$OUT" "A=1" "chargement proposé même sans changement (défaut oui)"
}
t_edit_load_abort() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n'
  IN=$'n\n'
  sx FAKE_VIM='printf "pas valide\n" > "$1"' 'senv edit; echo "rc=$? A=${A-absent}"'
  assert_eq "$OUT" "rc=1 A=absent" "rien chargé après abandon"
  assert_not_has "$ERR" "charger les variables" "chargement non proposé"
}
t_edit_script_no_load() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n'
  sxs edit
  assert_rc 0
  assert_not_has "$ERR" "charger les variables" "pas de chargement proposé en script"
}

t_ask_answers() {
  local a
  for a in o O oui OUI Oui y yes ' oui '; do
    IN="$a"$'\n'
    sx '_senv_ask "q ?" n && echo oui || echo non'
    assert_eq "$OUT" "oui" "réponse [$a] = oui"
  done
  for a in n N non NON no; do
    IN="$a"$'\n'
    sx '_senv_ask "q ?" o && echo oui || echo non'
    assert_eq "$OUT" "non" "réponse [$a] = non"
  done
  IN=$'peut-etre\noui\n'
  sx '_senv_ask "q ?" n && echo oui || echo non'
  assert_eq "$OUT" "oui" "réponse inconnue redemandée"
  assert_has "$ERR" "réponse non comprise" "réponse inconnue signalée"
  IN=$'\n'
  sx '_senv_ask "q ?" o && echo oui || echo non'
  assert_eq "$OUT" "oui" "Entrée = défaut"
  assert_has "$ERR" "q ? [O/n]" "défaut affiché"
  IN=
  sx '_senv_ask "q ?" o n && echo oui || echo non'
  assert_eq "$OUT" "non" "fin d'entrée = réponse prévue"
}

t_init_wipe_oui() {
  prep_keys
  printf 'A=1\n' > "$W/.env"
  echo OLD > "$W/.env.secure"
  IN=$'oui\nOui\n'
  sx 'senv init'
  assert_rc 0
  assert_eq "$(dec_secure "$W/.env.secure")" "A=1" "écrasé (réponse oui)"
  assert_nofile "$W/.env" ".env effacé (réponse Oui)"
}

t_edit_encrypt_fail() {
  prep_keys
  sx FAKE_AGE_FAIL=1 FAKE_VIM='echo A=1 > "$1"' 'senv edit'
  assert_rc 1
  assert_nofile "$W/.env.secure"
  assert_nofile "$W/.env.secure.new"
}

t_rekey() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=ancienne\n' pin
  cp "$W/.env.secure" "$T/orig"
  sx 'senv rekey'
  assert_rc 0
  assert_eq "$(sed -n 2p "$W/.env.secure")" "-> piv-p256 age1yubikeytouch" "chiffré pour la clé sans PIN"
  assert_eq "$(dec_secure "$W/.env.secure")" "A=ancienne" "contenu conservé"
  assert_same_file "$W/.env.secure.bak" "$T/orig" "sauvegarde .bak"
  assert_nofile "$W/.env.secure.new"
  assert_eq "$(ls "$T/tmp" "$(_tmpdir_expected)" 2>/dev/null | grep -c '^senv\.')" "0" "identités temporaires supprimées"
  sx 'senv load && echo "$A"'
  assert_eq "$OUT" "ancienne" "load fonctionne après rekey"
}

t_rekey_fail() {
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n' autre
  cp "$W/.env.secure" "$T/orig"
  sx 'senv rekey'
  assert_rc 1
  assert_same_file "$W/.env.secure" "$T/orig" "fichier inchangé"
  assert_nofile "$W/.env.secure.new"
}

t_setup() {
  TSHELL=/bin/bash
  sx 'senv setup'
  assert_rc 0
  assert_eq "$(readlink "$CFG/senv.sh")" "$SRC" "lien vers le dépôt"
  assert_has "$(cat "$H/.bashrc")" '. "$HOME/.config/senv/senv.sh"' ".bashrc"
  if [ "$OS" = Darwin ]; then
    assert_has "$(cat "$H/.bash_profile")" '.bashrc' ".bash_profile (macOS)"
  fi
  if [ "$SHNAME" = zsh ]; then
    assert_file "$H/.zshrc" ".zshrc (lancé depuis zsh)"
  else
    assert_nofile "$H/.zshrc" "pas de .zshrc sans zsh"
  fi
  assert_eq "$(grep -v '^#' "$CFG/identity.txt" | grep .)" "AGE-PLUGIN-YUBIKEY-1TOUCH" "clé réutilisée"
  sx 'senv setup'
  assert_rc 0
  assert_eq "$(grep -c 'config/senv/senv.sh' "$H/.bashrc")" "1" "idempotent"
  # Le .bashrc installé fournit bien la fonction senv
  rawx /bin/bash --norc --noprofile -c '. "$HOME/.bashrc"; senv version'
  assert_rc 0
  assert_has "$ERR" "senv: version" "senv disponible via .bashrc"
}

t_setup_zsh_user() {
  TSHELL=/bin/zsh
  sx 'senv setup'
  assert_rc 0
  assert_has "$(cat "$H/.zshrc" 2>/dev/null)" '.config/senv/senv.sh' ".zshrc (SHELL=zsh)"
  if command -v zsh >/dev/null 2>&1; then
    rawx "$(command -v zsh)" -f -c '. "$HOME/.zshrc"; senv version'
    assert_rc 0
    assert_has "$ERR" "senv: version" "senv disponible via .zshrc"
  fi
}

t_setup_new_key() {
  echo pin > "$T/yk_keys"
  IN=$'o\n'
  sx 'senv setup'
  assert_rc 0
  assert_has "$(cat "$T/yk_keys")" "pq2" "clé PQ créée"
  assert_has "$(cat "$CFG/identity.txt")" "AGE-PLUGIN-YUBIKEY-1PQ2" "clé enregistrée"
}

t_setup_no_yubikey() {
  sx FAKE_YK_ABSENT=1 'senv setup'
  assert_rc 1
  assert_has "$ERR" "senv est installé" "installation partielle signalée"
  assert_file "$H/.bashrc" ".bashrc écrit malgré l'échec"
  [ -L "$CFG/senv.sh" ] || [ -f "$CFG/senv.sh" ] && _ok || _fail "senv.sh installé malgré l'échec"
}

t_script_mode() {
  sxs version
  assert_rc 0
  assert_has "$ERR" "senv: version"
  local c
  for c in load set unset; do
    sxs $c
    assert_rc 1 "script $c refusé"
    assert_has "$ERR" "doit être lancé depuis le shell" "script $c"
  done
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n'
  sxs decode
  assert_rc 0
  assert_eq "$(cat "$W/.env" 2>/dev/null)" "A=1" "decode utilisable en script"
}

t_completion() {
  mkdir -p "$W/sub"
  touch "$W/a.env.secure" "$W/autre.txt"
  if [ "$SHNAME" = bash ]; then
    sx 'COMP_WORDS=(senv lo); COMP_CWORD=1; _senv_bash_complete; echo "${COMPREPLY[*]}"'
    assert_eq "$OUT" "load" "commande complétée"
    sx 'COMP_WORDS=(senv s); COMP_CWORD=1; _senv_bash_complete; echo "${COMPREPLY[*]}"'
    assert_eq "$OUT" "setup setup-key set" "plusieurs commandes"
    local c
    for c in decode load set unset edit rotate rekey; do
      sx "COMP_WORDS=(senv $c ''); COMP_CWORD=2; _senv_bash_complete; printf '%s\n' \"\${COMPREPLY[@]}\" | sort"
      assert_eq "$OUT" $'a.env.secure\nsub' "fichiers .secure pour $c"
    done
    sx "COMP_WORDS=(senv decode a.env.secure ''); COMP_CWORD=3; _senv_bash_complete; printf '%s\n' \"\${COMPREPLY[@]}\" | sort"
    assert_eq "$OUT" $'a.env.secure\nautre.txt\nsub' "sortie de decode"
    sx 'complete -p senv'
    assert_has "$OUT" "_senv_bash_complete" "complete enregistré"
  else
    sx 'print -r -- "$precmd_functions"'
    assert_has "$OUT" "_senv_compdef" "enregistrement différé sans compinit"
    rawx "$SHBIN" -f -c "autoload -Uz compinit; compinit -u -D; . '$SRC'; print -r -- \$_comps[senv]"
    assert_eq "$OUT" "_senv_zsh_complete" "compdef avec compinit"
  fi
}

t_zsh_options_restored() {
  [ "$SHNAME" = zsh ] || return 0
  prep_keys
  mk_secure "$W/.env.secure" $'A=1\n'
  sx 'before=$(setopt); senv load; after=$(setopt); [ "$before" = "$after" ] && echo same || { echo diff; diff <(echo "$before") <(echo "$after"); }; echo "$A"'
  assert_eq "$OUT" $'same\n1' "options zsh restaurées, export conservé"
}

# ---------------------------------------------------------------------------
# Clé principale, rotation, post-quantique

t_register_main_choice() {
  printf 'touch\npin\npq3\n' > "$T/yk_keys"
  sx 'senv register'
  assert_rc 0
  assert_eq "$(grep -v '^#' "$CFG/identity.txt" | grep .)" $'AGE-PLUGIN-YUBIKEY-1TOUCH\nAGE-PLUGIN-YUBIKEY-1PQ3' \
    "identité : toutes les clés toucher sans PIN"
  assert_eq "$(grep -v '^#' "$CFG/recipients.txt" | grep .)" "age1tagpq1pq3" "clé principale : la clé PQ"
  assert_eq "$(grep -v '^#' "$CFG/main-identity.txt" | grep .)" "AGE-PLUGIN-YUBIKEY-1PQ3" "identité principale"
  assert_mode "$CFG/main-identity.txt" "-rw-------"
  echo pq4 >> "$T/yk_keys"
  sx 'senv register'
  assert_eq "$(grep -v '^#' "$CFG/recipients.txt" | grep .)" "age1tagpq1pq3" "clé principale conservée"
  printf 'touch\npin\npq4\n' > "$T/yk_keys"
  sx 'senv register'
  assert_eq "$(grep -v '^#' "$CFG/recipients.txt" | grep .)" "age1tagpq1pq4" "clé principale absente : dernière PQ"
}

t_pick_slots() {
  sx 'printf "#  Serial: 1, Slot: 1\nAGE-A\n\n#  Serial: 1, Slot: 10\nAGE-B\n" | _senv_pick "" "#  Serial: 1, Slot: 10"'
  assert_eq "$(printf '%s\n' "$OUT" | grep -v '^#' | grep .)" "AGE-B" "Slot 10 ne correspond pas à Slot 1"
}

t_new_key() {
  printf 'touch\npq2\n' > "$T/yk_keys"
  sx 'senv register'
  IN=$'o\n'
  sx 'senv create-new-encryption-key'
  assert_rc 0
  assert_has "$(cat "$T/log/yk.log")" "--type tagpq --name senv-$(date +%Y%m%d) --touch-policy always --pin-policy never" "clé PQ, nom daté"
  assert_eq "$(grep -v '^#' "$CFG/recipients.txt" | grep .)" "age1tagpq1pq3" "nouvelle clé principale"
  assert_eq "$(grep -v '^#' "$CFG/main-identity.txt" | grep .)" "AGE-PLUGIN-YUBIKEY-1PQ3" "nouvelle identité principale"
  assert_eq "$(grep -v '^#' "$CFG/identity.txt" | grep .)" $'AGE-PLUGIN-YUBIKEY-1TOUCH\nAGE-PLUGIN-YUBIKEY-1PQ2\nAGE-PLUGIN-YUBIKEY-1PQ3' \
    "anciennes clés gardées pour déchiffrer"
  IN=$'o\n'
  sx 'senv create-new-encryption-key cle2'
  assert_has "$(cat "$T/log/yk.log")" "--name cle2" "nom donné"
  assert_eq "$(grep -v '^#' "$CFG/recipients.txt" | grep .)" "age1tagpq1pq4" "rotation suivante"
}

t_new_key_abort() {
  printf 'touch\npq2\n' > "$T/yk_keys"
  sx 'senv register'
  cp "$CFG/recipients.txt" "$T/orig"
  IN=$'n\n'
  sx 'senv create-new-encryption-key'
  assert_rc 1
  assert_same_file "$CFG/recipients.txt" "$T/orig" "clé principale inchangée"
}

# Bac à sable : clé principale pq2, ancienne clé touch
prep_rotation() {
  printf 'touch\npq2\n' > "$T/yk_keys"
  sx 'senv register'
}

t_load_main_key() {
  prep_rotation
  mk_secure "$W/.env.secure" $'A=1\n' pq2
  sx 'senv load && echo "$A"'
  assert_eq "$OUT" "1" "chargé"
  assert_not_has "$ERR" "clé principale" "aucun message"
  assert_eq "$(grep -c 'dec=1' "$T/log/age.log")" "1" "un seul déchiffrement"
}

t_load_other_key_reencrypt() {
  prep_rotation
  mk_secure "$W/.env.secure" $'A=1\n'
  cp "$W/.env.secure" "$T/orig"
  IN=$'\n'
  sx 'senv load && echo "$A"'
  assert_rc 0
  assert_eq "$OUT" "1" "chargé avec l'ancienne clé"
  assert_has "$ERR" "n'utilise pas la clé principale" "message"
  assert_has "$ERR" "rechiffrer .env.secure avec la clé principale ? [O/n]" "question, oui par défaut"
  assert_eq "$(sed -n 2p "$W/.env.secure")" "-> mlkem768p256tag age1tagpq1pq2" "rechiffré avec la clé principale"
  assert_eq "$(dec_secure "$W/.env.secure")" "A=1" "contenu conservé"
  assert_same_file "$W/.env.secure.bak" "$T/orig" "ancienne version en .bak"
  : > "$T/log/age.log"
  sx 'senv load'
  assert_not_has "$ERR" "clé principale" "plus de message ensuite"
}

t_load_other_key_no() {
  prep_rotation
  mk_secure "$W/.env.secure" $'A=1\n'
  cp "$W/.env.secure" "$T/orig"
  IN=$'n\n'
  sx 'senv load && echo "$A"'
  assert_rc 0
  assert_eq "$OUT" "1" "chargé"
  assert_same_file "$W/.env.secure" "$T/orig" "fichier inchangé"
  assert_nofile "$W/.env.secure.bak"
}

t_load_other_key_encrypt_fail() {
  prep_rotation
  mk_secure "$W/.env.secure" $'A=1\n'
  cp "$W/.env.secure" "$T/orig"
  IN=$'o\n'
  printf 'age1yubikeytouch\nage1tagpq1pq2\n' > "$CFG/recipients.txt"
  sx 'senv load; echo "rc=$? $A"'
  assert_eq "$OUT" "rc=1 1" "variables chargées, échec signalé"
  assert_same_file "$W/.env.secure" "$T/orig" "fichier inchangé"
  assert_nofile "$W/.env.secure.new"
}

t_load_no_key() {
  prep_rotation
  mk_secure "$W/.env.secure" $'A=1\n' autre
  sx 'senv load'
  assert_rc 1
  assert_has "$ERR" "échec du déchiffrement"
}

t_load_without_main_identity() {
  prep_keys
  rm -f "$CFG/main-identity.txt"
  mk_secure "$W/.env.secure" $'A=1\n'
  sx 'senv load && echo "$A"'
  assert_eq "$OUT" "1" "chargé"
  assert_has "$ERR" "lancez 'senv register'" "conseil register"
}

t_decode_unset_other_key() {
  prep_rotation
  mk_secure "$W/.env.secure" $'A=1\n'
  sx 'senv decode'
  assert_rc 0
  assert_eq "$(cat "$W/.env")" "A=1" "decode"
  assert_has "$ERR" "n'utilise pas la clé principale" "message decode"
  sx 'A=x; senv unset; echo "${A-vide}"'
  assert_eq "$OUT" "vide" "unset"
  assert_has "$ERR" "n'utilise pas la clé principale" "message unset"
}

t_edit_other_key() {
  prep_rotation
  mk_secure "$W/.env.secure" $'A=1\n'
  IN=$'n\n'
  sx 'senv edit'
  assert_rc 0
  assert_eq "$(sed -n 2p "$W/.env.secure")" "-> mlkem768p256tag age1tagpq1pq2" "rechiffré même sans changement"
  assert_eq "$(dec_secure "$W/.env.secure")" "A=1" "contenu conservé"
}

t_rotate() {
  prep_rotation
  mk_secure "$W/.env.secure" $'A=1\n'
  mk_secure "$W/sub/x.secure" $'B=2\n'
  cp "$W/.env.secure" "$T/orig"
  sx 'senv rotate'
  assert_rc 0
  assert_eq "$(sed -n 2p "$W/.env.secure")" "-> mlkem768p256tag age1tagpq1pq2" "rechiffré"
  assert_eq "$(dec_secure "$W/.env.secure")" "A=1" "contenu conservé"
  assert_same_file "$W/.env.secure.bak" "$T/orig" ".bak"
  assert_eq "$(sed -n 2p "$W/sub/x.secure")" "-> piv-p256 age1yubikeytouch" "autres fichiers non touchés"
  sx 'senv rotate sub/x.secure'
  assert_rc 0
  assert_eq "$(sed -n 2p "$W/sub/x.secure")" "-> mlkem768p256tag age1tagpq1pq2" "fichier en paramètre"
}

t_remove_key() {
  prep_rotation
  IN=$'1\no\n'
  sx 'senv remove-encryption-key'
  assert_rc 0
  assert_has "$ERR" "1. touch - classique P-256, NON post-quantique - créée : Thu, 01 Jan 2026 00:00:00 +0000 - slot 1" "liste : clé classique"
  assert_has "$ERR" "2. pq2 - post-quantique (ML-KEM-768 + P-256) - créée : Thu, 01 Jan 2026 00:00:00 +0000 - slot 2  [clé principale]" "liste : clé principale"
  assert_has "$(cat "$T/log/ykman.log")" "ykman --device 12345678 piv certificates delete 82" "certificat supprimé"
  assert_has "$(cat "$T/log/ykman.log")" "ykman --device 12345678 piv keys delete 82" "clé supprimée"
  assert_eq "$(cat "$T/yk_keys")" $'-\npq2' "clé retirée de la YubiKey"
  assert_eq "$(grep -v '^#' "$CFG/identity.txt" | grep .)" "AGE-PLUGIN-YUBIKEY-1PQ2" "identité mise à jour"
  assert_eq "$(grep -v '^#' "$CFG/recipients.txt" | grep .)" "age1tagpq1pq2" "clé principale inchangée"
}

t_remove_key_refused() {
  prep_rotation
  IN=$'2\n'
  sx 'senv remove-encryption-key'
  assert_rc 1
  assert_has "$ERR" "c'est la clé principale" "clé principale protégée"
  IN=$'\n'
  sx 'senv remove-encryption-key'
  assert_rc 1
  assert_has "$ERR" "abandon" "Entrée : abandon"
  IN=$'9\n'
  sx 'senv remove-encryption-key'
  assert_rc 1
  assert_has "$ERR" "numéro invalide" "numéro hors liste"
  IN=$'1\nn\n'
  sx 'senv remove-encryption-key'
  assert_rc 1
  assert_nofile "$T/log/ykman.log" "ykman jamais appelé"
  assert_eq "$(cat "$T/yk_keys")" $'touch\npq2' "aucune clé supprimée"
}

t_remove_key_ykman_fail() {
  prep_rotation
  IN=$'1\no\n'
  sx FAKE_YKMAN_FAIL=1 'senv remove-encryption-key'
  assert_rc 1
  assert_has "$ERR" "clé conservée"
  assert_eq "$(cat "$T/yk_keys")" $'touch\npq2' "aucune clé supprimée"
  IN=$'1\no\n'
  sx FAKE_YKMAN_NOKEYDEL=1 'senv remove-encryption-key'
  assert_rc 0
  assert_has "$ERR" "clé privée non effacée" "firmware ancien signalé"
  assert_eq "$(cat "$T/yk_keys")" $'-\npq2' "certificat supprimé"
}

t_remove_key_no_ykman() {
  prep_rotation
  mkdir -p "$T/nobin"
  ln -s "$FAKEBIN/age" "$FAKEBIN/age-plugin-yubikey" "$FAKEBIN/vim" "$T/nobin/"
  TPATH=$T/nobin:/usr/bin:/bin
  IN=$'1\no\n'
  sx 'senv remove-encryption-key'
  assert_rc 1
  assert_has "$ERR" "ykman --device 12345678 piv certificates delete 82" "commande manuelle"
  assert_eq "$(cat "$T/yk_keys")" $'touch\npq2' "aucune clé supprimée"
}

t_usage_history() {
  local w u
  prep_rotation
  w=$(cd "$W" && pwd -P) u=$CFG/usage.txt
  mk_secure "$W/.env.secure" $'A=1\n'
  mk_secure "$W/b.secure" $'B=2\n' pq2
  IN=$'n\n'
  sx 'senv load'
  assert_rc 0
  sx 'senv load b.secure'
  assert_rc 0
  assert_has "$(cat "$u")" "K|age1yubikeytouch|" "ancienne clé : dernière utilisation"
  assert_has "$(cat "$u")" "K|age1tagpq1pq2|" "clé principale : dernière utilisation"
  assert_eq "$(grep -c "^F|age1yubikeytouch|.*|$w/.env.secure\$" "$u")" "1" "fichier -> ancienne clé"
  assert_eq "$(grep -c "^F|age1tagpq1pq2|.*|$w/b.secure\$" "$u")" "1" "fichier -> clé principale"
  assert_mode "$u" "-rw-------"
  sx 'senv load b.secure'
  assert_eq "$(grep -c '^K|age1tagpq1pq2|' "$u")" "1" "une ligne par clé"

  # Refus du rechiffrement puis de la suppression : fichier signalé
  IN=$'1\nn\nn\n'
  sx 'senv remove-encryption-key'
  assert_rc 1
  assert_has "$ERR" "dernière utilisation ici : 2" "date affichée"
  assert_has "$ERR" "encore chiffrés avec 'touch'" "fichiers listés"
  assert_has "$ERR" "$w/.env.secure" "chemin listé"
  assert_not_has "$ERR" "$w/b.secure" "fichier de la clé principale non listé"
  assert_has "$ERR" "ATTENTION" "avertissement"
  assert_eq "$(cat "$T/yk_keys")" $'touch\npq2' "aucune clé supprimée"

  # Rechiffrement accepté puis suppression
  IN=$'1\no\no\n'
  sx 'senv remove-encryption-key'
  assert_rc 0
  assert_eq "$(sed -n 2p "$W/.env.secure")" "-> mlkem768p256tag age1tagpq1pq2" "rechiffré avant suppression"
  assert_has "$ERR" "aucun fichier connu de cette machine" "plus aucun fichier"
  assert_eq "$(grep -c "^F|age1tagpq1pq2|.*|$w/.env.secure\$" "$u")" "1" "historique mis à jour"
  assert_eq "$(cat "$T/yk_keys")" $'-\npq2' "clé supprimée"
}

t_usage_no_trace() {
  prep_rotation
  IN=$'1\nn\n'
  sx 'senv remove-encryption-key'
  assert_rc 1
  assert_has "$ERR" "dernière utilisation ici : aucune trace" "jamais utilisée"
  assert_has "$ERR" "aucune trace d'utilisation de cette clé sur cette machine" "avertissement"
}

t_usage_init_rotate() {
  local w
  prep_rotation
  w=$(cd "$W" && pwd -P)
  printf 'A=1\n' > "$W/.env"
  IN=$'n\n'
  sx 'senv init'
  assert_eq "$(grep -c "^F|age1tagpq1pq2|.*|$w/.env.secure\$" "$CFG/usage.txt")" "1" "init noté"
  mk_secure "$W/c.secure" $'C=3\n'
  sx 'senv rotate c.secure'
  assert_rc 0
  assert_has "$(cat "$CFG/usage.txt")" "K|age1yubikeytouch|" "rotate : ancienne clé notée"
  assert_eq "$(grep -c "^F|age1tagpq1pq2|.*|$w/c.secure\$" "$CFG/usage.txt")" "1" "rotate : fichier -> clé principale"
}

t_setup_existing_legacy() {
  TSHELL=/bin/bash
  IN=$'o\n'
  sx 'senv setup'
  assert_rc 0
  assert_has "$ERR" "n'est pas post-quantique" "ancienne clé détectée"
  assert_has "$(cat "$T/log/yk.log")" "--type tagpq --name senv --touch-policy" "clé PQ créée"
  assert_eq "$(grep -v '^#' "$CFG/recipients.txt" | grep .)" "age1tagpq1pq3" "clé principale PQ"
  assert_has "$(cat "$CFG/identity.txt")" "AGE-PLUGIN-YUBIKEY-1TOUCH" "ancienne clé gardée"
}

t_setup_reuse_pq() {
  TSHELL=/bin/bash
  printf 'touch\npq2\n' > "$T/yk_keys"
  IN=$'o\n'
  sx 'senv setup'
  assert_rc 0
  assert_has "$ERR" "clé age post-quantique" "clé PQ réutilisée"
  assert_not_has "$(cat "$T/log/yk.log")" "--generate" "aucune clé créée"
  assert_eq "$(grep -v '^#' "$CFG/recipients.txt" | grep .)" "age1tagpq1pq2" "clé principale"
}

t_init_pq() {
  printf 'pq1\n' > "$T/yk_keys"
  sx 'senv register'
  printf 'A=1\n' > "$W/.env"
  IN=$'n\n'
  sx 'senv init'
  assert_rc 0
  assert_eq "$(sed -n 2p "$W/.env.secure")" "-> mlkem768p256tag age1tagpq1pq1" "init chiffre en PQ"
  sx 'senv load && echo "$A"'
  assert_eq "$OUT" "1" "load PQ"
}

# Dossier temporaire utilisé par senv (/dev/shm sous Linux)
_tmpdir_expected() {
  if [ "$OS" = Linux ] && [ -d /dev/shm ] && [ -w /dev/shm ]; then echo /dev/shm; else echo "$T/tmp"; fi
}

# ---------------------------------------------------------------------------
# Lancement

run_test() {
  CUR=$1
  case $CUR in *"$FILTER"*) ;; *) return 0 ;; esac
  local before=$FAIL
  new_sandbox
  "$CUR"
  if [ $FAIL -eq $before ]; then
    rm -rf "$T"
  else
    echo "        (bac à sable conservé : $T)"
  fi
}

echo "senv.sh : $SRC"
SHNAME=static SHBIN= SHFLAGS=
for t in $(declare -F | awk '{print $3}' | grep '^s_'); do run_test "$t"; done

for s in $SHELLS; do
  SHBIN=$(command -v "$s") || { echo "shell introuvable : $s"; FAIL=$((FAIL + 1)); continue; }
  SHNAME=$(basename "$s")
  case $SHNAME in
    zsh*) SHFLAGS=-f ;;
    bash*) SHFLAGS="--norc --noprofile" ;;
    *) SHFLAGS= ;;
  esac
  echo "== $SHNAME ($("$SHBIN" -c 'echo ${BASH_VERSION:-$ZSH_VERSION}'))"
  for t in $(declare -F | awk '{print $3}' | grep '^t_'); do run_test "$t"; done
done

echo
if [ $FAIL -eq 0 ]; then
  printf '\033[32mOK\033[0m : %d vérifications\n' "$PASS"
else
  printf '\033[31m%d échec(s)\033[0m, %d réussite(s)\nTests en échec :%s\n' "$FAIL" "$PASS" "$FAILED_TESTS"
  exit 1
fi
