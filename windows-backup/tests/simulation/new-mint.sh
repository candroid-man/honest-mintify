#!/usr/bin/env bash
# Rehearsal, part 3: Margaret's files go onto the real Linux Mint system, unpacked from its official ISO.
# Usage: sudo new-mint.sh <backup folder> <mint root folder>
set -euo pipefail
B="$(readlink -f "$1")"; M="$(readlink -f "$2")"; HERE="$(dirname "$(readlink -f "$0")")"; FAILED=0
check() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; FAILED=1; fi; }
# shellcheck disable=SC1091
( . "$M/etc/os-release"; echo "System: $PRETTY_NAME" ); cat "$M/etc/linuxmint/info"
mkdir -p "$M/media/usb" "$M/sim"; cp "$HERE"/*.py "$M/sim/"; cp "$GECKOWEBDRIVER/geckodriver" "$M/sim/"
pip install --quiet --target "$M/sim/lib" selenium
as_margaret() { systemd-run -q -M mint --uid=margaret --pipe --wait -E HOME=/home/margaret -E LANG=en_US.UTF-8 -E MOZ_HEADLESS=1 -E PYTHONPATH=/sim/lib -E GECKO=/sim/geckodriver -E TMPDIR=/tmp --working-directory=/home/margaret "$@"; }
# The backup is mounted the way Mint mounts an exFAT USB: owned by the user, everything executable.
chmod -R a+rwX "$B"
systemd-nspawn -q -b -D "$M" -M mint --bind="$B:/media/usb" --capability=CAP_NET_ADMIN --private-network >/tmp/nspawn.log 2>&1 &
for _ in $(seq 90); do systemctl -M mint is-system-running 2>/dev/null | grep -qE 'running|degraded' && break; sleep 2; done
systemd-run -q -M mint --pipe --wait useradd -m -s /bin/bash -G sudo margaret
echo 'margaret ALL=(ALL) NOPASSWD: ALL' > "$M/etc/sudoers.d/sim"; chmod 440 "$M/etc/sudoers.d/sim"
systemctl -M mint start NetworkManager || true
as_margaret bash -c 'for t in rsync python3 nmcli sha256sum xdg-user-dir firefox; do command -v $t || echo "MISSING $t"; done'
as_margaret timeout 90 firefox --headless --screenshot /tmp/x.png about:blank || true; sleep 3
printf '2\ny\ny\ny\n\n\n\n' | as_margaret bash "/media/usb/Restore tools/restore-mint.sh" 2>&1 | tr '\r' '\n' | grep -vE '%.*B/s' | tee /tmp/out.txt || true
O="/home/margaret/Desktop/OLD FILES"
check "the restore says every file matches" 'grep -qE "All [0-9]+ restored files match" /tmp/out.txt'
check "every one of Margaret's files is on the Mint desktop, checked separately" 'as_margaret python3 /sim/files.py check "$O" /media/usb/margaret.json'
check "OneDrive files are inside, app settings are not" '[[ -f "$M$O/OneDrive/kept here.docx" && ! -e "$M$O/AppData" ]]'
P="$(find "$M/home/margaret" -name logins.json -path '*irefox*' -not -path '*before-restore*' -not -path '*OLD FILES*' | head -1)"; P="${P#"$M"}"
check "Firefox on Mint opens her bookmarks and passwords" 'as_margaret python3 /sim/browsers.py check-firefox "$(dirname "$P")"'
check "home Wi-Fi is set up to join by itself" '[[ "$(systemd-run -q -M mint --pipe --wait nmcli -s -g connection.autoconnect,802-11-wireless-security.psk connection show "Smith Home" | tr -d "\r" | paste -sd,)" == "yes,made up pass" ]]'
machinectl terminate mint || true
exit $FAILED
