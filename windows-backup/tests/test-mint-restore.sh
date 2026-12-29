#!/usr/bin/env bash
# Restores a backup made on Windows with restore-mint.sh into an empty home folder.
# Usage: test-mint-restore.sh <backup folder>
set -euo pipefail
B="$(readlink -f "$1")"; H="$(mktemp -d)"; O="$H/Desktop/OLD FILES"; export HOME="$H"; unset XDG_CONFIG_HOME
P="$H/.mozilla/firefox"; mkdir -p "$P/new.default-release"
printf '[Install4F96D1932A9F858E]\nDefault=new.default-release\nLocked=1\n\n[Profile0]\nPath=new.default-release\n' > "$P/profiles.ini"
rm -rf "$B"/Files/C/Windows.old    # leave one user, so nothing needs a numbered choice
check() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; FAILED=1; fi; }
FAILED=0
bash "$B/Restore tools/restore-mint.sh" < <(yes y) && RC=0 || RC=$?
check "exit code 0" '((RC == 0))'
check "documents" '[[ "$(cat "$O/Documents/letter.txt")" == hello ]]'
check "unicode picture" 'compgen -G "$O/Pictures/Café*.jpg" >/dev/null'
check "3000 small files" '[[ $(find "$O/Music" -type f | wc -l) == 3000 ]]'
check "OLD FILES is all that was added, with loose files and OneDrive inside" '[[ "$(ls "$H")" == Desktop && -f "$O/OneDrive/local.docx" && -f "$O/Videos.bin" && ! -e "$O/AppData" ]]'
check "files are not executable" '[[ ! -x "$O/Documents/letter.txt" ]]'
check "firefox logins" 'cmp -s "$P/new.default-release/logins.json" "$B"/Files/C/Users/bob/AppData/Roaming/Mozilla/Firefox/Profiles/*/logins.json'
check "whole checksum list, checked by Linux" '(cd "$B" && grep -v "Windows.old" SHA256SUMS.txt | sha256sum --quiet -c -)'
nmc() { sudo nmcli -s -g "$1" connection show "$2" 2>/dev/null; }
check "wifi password carried over" '[[ "$(nmc 802-11-wireless-security.psk "Home & Garden")" == "pass & word 1" ]]'
check "wifi joins by itself" '[[ "$(nmc connection.autoconnect "Home & Garden")" == yes ]]'
check "wifi is saved for good" 'sudo grep -rqs "Home & Garden" /etc/NetworkManager/system-connections /etc/netplan'
check "wifi set to manual stays manual" '[[ "$(nmc connection.autoconnect Cafe)" == no ]]'
check "wifi passwords deleted when asked" '[[ ! -e "$B/Wi-Fi" ]]'
rm -rf "$O/Documents"; mkdir "$O/Documents"; echo other > "$O/Documents/letter.txt"
bash "$B/Restore tools/restore-mint.sh" >/dev/null < <(yes y) && RC=0 || RC=$?
check "existing file kept and reported" '((RC == 1)) && [[ "$(cat "$O/Documents/letter.txt")" == other ]] && grep -q letter.txt "$O/restore-problems.txt"'
exit $FAILED
