#!/usr/bin/env bash
# Restores a backup made on Windows with restore-mint.sh into an empty home folder.
# Usage: test-mint-restore.sh <backup folder>
set -euo pipefail
B="$(readlink -f "$1")"; H="$(mktemp -d)"; O="$H/Desktop/OLD FILES"; export HOME="$H"; unset XDG_CONFIG_HOME
P="$H/.mozilla/firefox"; mkdir -p "$P/new.default-release"
printf '[Install4F96D1932A9F858E]\nDefault=new.default-release\nLocked=1\n\n[Profile0]\nPath=new.default-release\n' > "$P/profiles.ini"
check() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; FAILED=1; fi; }
FAILED=0
bash "$B/Restore tools/restore-mint.sh" < <(yes y) && RC=0 || RC=$?
check "exit code 0" '((RC == 0))'
check "documents" '[[ "$(cat "$O/Documents/letter.txt")" == hello ]]'
check "unicode picture" 'compgen -G "$O/Pictures/Café*.jpg" >/dev/null'
check "3000 small files" '[[ $(find "$O/Music" -type f | wc -l) == 3000 ]]'
check "OLD FILES is all that was added, with loose files and OneDrive inside" '[[ "$(ls "$H")" == Desktop && -f "$O/OneDrive/local.docx" && -f "$O/Videos.bin" && ! -e "$O/AppData" ]]'
check "files are not executable" '[[ ! -x "$O/Documents/letter.txt" ]]'
check "firefox logins" 'cmp -s "$P/new.default-release/logins.json" "$B/Other files/C/Users/bob/AppData"/Roaming/Mozilla/Firefox/Profiles/*/logins.json'
check "whole checksum list, checked by Linux" '(cd "$B" && sha256sum --quiet -c SHA256SUMS.txt)'
nmc() { sudo nmcli -s -g "$1" connection show "$2" 2>/dev/null; }
check "wifi password carried over" '[[ "$(nmc 802-11-wireless-security.psk "Home & Garden")" == "pass & word 1" ]]'
check "wifi joins by itself" '[[ "$(nmc connection.autoconnect "Home & Garden")" == yes ]]'
check "wifi is saved for good" 'sudo grep -rqs "Home & Garden" /etc/NetworkManager/system-connections /etc/netplan'
check "wifi set to manual stays manual" '[[ "$(nmc connection.autoconnect Cafe)" == no ]]'
check "wifi passwords deleted when asked" '[[ ! -e "$B/Wi-Fi" ]]'
rm -rf "$O/Documents"; mkdir "$O/Documents"; echo other > "$O/Documents/letter.txt"
bash "$B/Restore tools/restore-mint.sh" >/dev/null < <(yes y) && RC=0 || RC=$?
check "existing file kept and reported" '((RC == 1)) && [[ "$(cat "$O/Documents/letter.txt")" == other ]] && grep -q letter.txt "$O/restore-problems.txt"'
# A backup with two people, and one from before Files held the folders directly.
mini() { rm -rf "$H/Desktop" "$H/mini"; mkdir -p "$H/mini/Reports"; while (($#)); do mkdir -p "$H/mini/$(dirname "$1")"; echo "$1" > "$H/mini/$1"; shift; done; (cd "$H/mini" && find Files -type f -print0 | xargs -0 sha256sum -b > SHA256SUMS.txt); }
mini "Files/ann/Documents/a.txt" "Files/ben/Documents/b.txt" "Other files/C/Users/ben/AppData/x.ini" "Other files/C/Terry/t.txt"
printf 'Users\\ann\tFiles\\ann\nUsers\\ben\tFiles\\ben\n' > "$H/mini/Reports/People.txt"
OUT="$(bash "$B/Restore tools/restore-mint.sh" "$H/mini" < <(echo 2; yes y))" && RC=0 || RC=$?
check "two people: the chosen one is restored" '((RC == 0)) && [[ -f "$O/Documents/b.txt" && ! -e "$O/Documents/a.txt" && ! -e "$O/ben" && "$OUT" == *C/Terry* && "$OUT" == *"All 1 restored"* ]]'
mini "Files/C/Users/bob/Documents/a.txt" "Files/C/Users/bob/AppData/x.ini" "Files/C/Users/Public/p.txt" "Files/D/d.txt"
OUT="$(bash "$B/Restore tools/restore-mint.sh" "$H/mini" < <(yes y))" && RC=0 || RC=$?
check "older backup layout still restores" '((RC == 0)) && [[ -f "$O/Documents/a.txt" && ! -e "$O/AppData" && "$OUT" == *Files/D/d.txt* && "$OUT" == *"All 1 restored"* ]]'
exit $FAILED
