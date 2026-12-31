#!/usr/bin/env bash
# Puts a backup made by Backup.ps1 into an OLD FILES folder on the Linux Mint desktop, and checks every file.
# Run as the customer, NOT with sudo:   bash restore-mint.sh
# Existing files are never overwritten.
set -euo pipefail

if [[ -t 1 ]]; then
  R=$'\e[0m'; B=$'\e[1m'; CY=$'\e[36m'; GR=$'\e[32m'; YE=$'\e[33m'; RE=$'\e[31m'
else R=''; B=''; CY=''; GR=''; YE=''; RE=''; fi
die()     { printf '%s!! %s%s\n' "$RE" "$1" "$R" >&2; exit 1; }
warn()    { printf '%s!! %s%s\n' "$YE" "$1" "$R"; }
good()    { printf '%sOK %s%s\n' "$GR" "$1" "$R"; }
section() { printf '\n%s━━ %s%s\n' "$CY$B" "$1" "$R"; }
ask()     { local a; read -rp "$YE? $1$R (type y or n, then Enter. Enter alone = no) " a; [[ "$a" =~ ^[Yy] ]]; }
choose()  { # $1 = question, rest = choices; answer in $PICK
  local q="$1" i n; shift
  if (($# == 1)); then PICK="$1"; return; fi
  i=1; for n in "$@"; do printf '  %d) %s\n' "$i" "$n"; i=$((i+1)); done
  while read -rp "$YE? $q$R Type a number from the list, then press Enter: " n; do [[ "$n" =~ ^[0-9]+$ ]] && ((n >= 1 && n <= $#)) && { PICK="${!n}"; return; }; done
  die "No choice made."
}

[[ $EUID -ne 0 ]] || die "Run this without sudo, signed in as the customer."
command -v rsync >/dev/null || die "rsync is missing. Run: sudo apt install rsync"
BACKUP="${1:-$(dirname "$(dirname "$(readlink -f "$0")")")}"
SUMS="$BACKUP/SHA256SUMS.txt"
[[ -f "$SUMS" ]] || die "$BACKUP is not a finished backup."

section "Whose files?"
shopt -s nullglob dotglob
# Reports/People.txt says whose folders are in Files. Backups made before it existed have Files/C/Users/name instead.
declare -A folder app; homes=(); TOP=Files
if [[ -f "$BACKUP/Reports/People.txt" ]]; then
  TOP="Other files"
  while IFS=$'\t' read -r w to; do
    [[ -n "$w" ]] || continue
    n="${w##*\\}"; f="$BACKUP/${to//\\//}"; [[ -d "$f" ]] || continue
    homes+=("$n"); folder["$n"]="$f"; app["$n"]="$BACKUP/$TOP/C/Users/$n/AppData"
    for a in "$BACKUP/$TOP"/*/Users/"$n"/AppData; do app["$n"]="$a"; done
  done < <(tr -d '\r' < "$BACKUP/Reports/People.txt")
fi
for d in "$BACKUP/$TOP"/*/Users/*/; do
  d="${d%/}"; n="${d##*/}"
  [[ "$n" == Public || -n "${folder["$n"]:-}" ]] || { homes+=("$n"); folder["$n"]="$d"; app["$n"]="$d/AppData"; }
done
((${#homes[@]})) || die "No user folders in this backup."
choose "Restore whose files?" "${homes[@]}"; WHO="$PICK"; FROM="${folder["$WHO"]}"; APP="${app["$WHO"]}"
DESK="$(xdg-user-dir DESKTOP 2>/dev/null || true)"     # follows the Mint language
[[ -n "$DESK" && "${DESK%/}" != "${HOME%/}" ]] || DESK="$HOME/Desktop"
OLD="$DESK/OLD FILES"
printf '  %s  ->  %s\n' "$WHO" "$OLD"
ask "Start?" || exit 0

section "Copying"
LIST="$(mktemp)"; trap 'rm -f "$LIST"' EXIT
COPYFAIL=0
mkdir -p "$OLD"
rm -f "$OLD/restore-problems.txt"
# The old folders are kept as they were. Windows shortcuts, desktop.ini and ntuser files do nothing on Mint.
# chmod: USB drives mark everything executable.
rsync -rt --ignore-existing --chmod=D755,F644 --info=progress2 --exclude='/AppData' --exclude='*.lnk' --exclude='desktop.ini' \
  --exclude='[Nn][Tt][Uu][Ss][Ee][Rr].*' "$FROM/" "$OLD/" || COPYFAIL=1
# Point this user's lines of the checksum list at the restored files.
P="${FROM#"$BACKUP"/}/" T="$OLD/" awk 'BEGIN { p = ENVIRON["P"]; t = ENVIRON["T"] }
  { f = substr($0, 67) } index(f, p) != 1 { next } { r = substr(f, length(p) + 1) }
  r ~ /^AppData\// || r ~ /\.lnk$/ || r ~ /(^|\/)desktop\.ini$/ || tolower(r) ~ /(^|\/)ntuser\.[^\/]*$/ { next }
  { print substr($0, 1, 64) " *" t r }' "$SUMS" > "$LIST"
((COPYFAIL)) && warn "rsync reported errors. The check below names the files."

section "Checking every restored file"
TOTAL=$(wc -l < "$LIST"); STATUS=0
if ((TOTAL == 0)); then warn "There were no files to restore."
elif BAD="$(sha256sum --quiet -c "$LIST" 2>&1)"; then good "All $TOTAL restored files match the backup."
else
  STATUS=1
  printf '%s\n' "$BAD" > "$OLD/restore-problems.txt"
  printf '%s\n' "$BAD" | head -20
  warn "Some files are missing or differ. Full list: $OLD/restore-problems.txt"
fi

section "Firefox"
ff=(); for p in "$APP"/Roaming/Mozilla/Firefox/Profiles/*/; do [[ -f "$p/places.sqlite" || -f "$p/logins.json" ]] && ff+=("${p%/}"); done
if ((${#ff[@]})) && ask "Restore Firefox bookmarks and passwords?"; then
  choose "Which profile?" "${ff[@]}"; SRC="$PICK"
  INI=''
  find_ini() {
    local b; INI=''
    for b in "$HOME/.config/mozilla/firefox" "$HOME/.mozilla/firefox" "$HOME/.var/app/org.mozilla.firefox/config/mozilla/firefox" "$HOME/.var/app/org.mozilla.firefox/.mozilla/firefox"; do
      [[ -f "$b/profiles.ini" ]] && { INI="$b/profiles.ini"; return 0; }
    done; return 1
  }
  while ! find_ini || pgrep -u "$EUID" -f '(^|/)firefox(-bin)?( |$)' >/dev/null; do
    ask "Open Firefox once, then close it completely. Ready? (n = skip)" || { INI=''; break; }
  done
  if [[ -n "$INI" ]]; then
    REL="$(awk -F= '/^\[/ { i = ($0 ~ /^\[Install/) } i && $1 == "Default" { sub(/^Default=/, ""); print; exit }' "$INI" | tr -d '\r')"
    TO="$(dirname "$INI")/$REL"
    if [[ -n "$REL" && -d "$TO" ]]; then
      cp -a "$TO" "$TO.before-restore-$(date +%s)"
      # Whole profiles do not always survive a move between systems; these files do.
      rm -f "$TO"/places.sqlite-* "$TO"/favicons.sqlite-* "$TO"/formhistory.sqlite-*
      for f in places.sqlite places.sqlite-wal favicons.sqlite favicons.sqlite-wal logins.json logins-backup.json key4.db cert9.db formhistory.sqlite; do
        [[ -f "$SRC/$f" ]] && install -m 600 "$SRC/$f" "$TO/$f"
      done
      good "Firefox bookmarks, history and passwords are back."
    else warn "Could not tell which Firefox profile is in use. Import the bookmarks file by hand."; fi
  fi
elif ((${#ff[@]} == 0)); then echo "No Firefox profile in this backup."; fi

section "Other browsers"
for f in "$BACKUP"/Browsers/*bookmarks.html; do echo "Bookmarks: $f"; done
echo "Firefox: Bookmarks > Manage bookmarks > Import and Backup > Import from HTML."
echo "Chrome or Brave: Bookmark manager > Import. Their passwords are not in the backup."

wifi=("$BACKUP"/Wi-Fi/*.xml)
if ((${#wifi[@]})); then
  section "Wi-Fi networks"
  WFAIL=0
  # Prints one network per four lines: name, hidden yes/no, autoconnect yes/no, security. Then the password.
  read_wifi() {
    python3 -I - "$1" <<'PY'
import sys, xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot()
def get(tag):
    for e in root.iter():
        if e.tag.rsplit('}', 1)[-1] == tag: return e.text or ''
    return ''
ssid = bytes.fromhex(get('hex')).decode('utf-8', 'replace') if get('hex') else [e for e in root.iter() if e.tag.endswith('}SSID')][0].find('./{*}name').text
auth = get('authentication')
kind = {'open': 'open', 'OWE': 'owe', 'WPAPSK': 'wpa-psk', 'WPA2PSK': 'wpa-psk', 'WPA3SAE': 'wpa-psk' if get('transitionMode') == 'true' else 'sae'}.get(auth, '')
if auth == 'open' and get('encryption') != 'none': kind = ''   # WEP
print(ssid, 'yes' if get('nonBroadcast') == 'true' else 'no', 'no' if get('connectionMode') == 'manual' else 'yes', kind, get('keyMaterial'), sep='\n')
PY
  }
  nm() { nmcli "$@" >/dev/null 2>&1 || sudo nmcli "$@" >/dev/null; }
  for f in "${wifi[@]}"; do
    mapfile -t n < <(read_wifi "$f")
    ssid="${n[0]:-}"; kind="${n[3]:-}"
    [[ -n "$ssid" && -n "$kind" ]] || { warn "Skipped ${f##*/}: not supported on Mint."; WFAIL=1; continue; }
    if nmcli -g NAME connection show 2>/dev/null | grep -qxF -- "$ssid"; then echo "$ssid is already set up."; continue; fi
    args=(connection add type wifi ifname '*' con-name "$ssid" ssid "$ssid" 802-11-wireless.hidden "${n[1]}" connection.autoconnect "${n[2]}")
    [[ "$kind" == open ]] || args+=(wifi-sec.key-mgmt "$kind")
    [[ "$kind" == wpa-psk || "$kind" == sae ]] && args+=(wifi-sec.psk "${n[4]:-}")
    if nm "${args[@]}"; then good "$ssid added. This PC joins it by itself when in range."; else warn "Could not add $ssid."; WFAIL=1; fi
  done
  if ((WFAIL == 0)) && ask "Delete the plain-text Wi-Fi passwords from the backup now?"; then rm -rf -- "$BACKUP/Wi-Fi"; good "Deleted."; fi
fi

section "Not restored automatically"
echo "App settings (AppData), if you saved them, stay in the backup, along with:"
for d in "$BACKUP/$TOP"/*/* "$BACKUP/$TOP"/*/Users/Public; do [[ "${d##*/}" == Users || ! -e "$d" ]] || echo "  $d"; done
echo "What each old program becomes on Mint: $BACKUP/Reports/Apps.csv"
exit $STATUS
