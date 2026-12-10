#!/bin/bash
# Mirror the KDE Connect phone with scrcpy over USB, else over Android wireless debugging (TLS).
# Usage: kdeconnect-scrcpy [kdeconnect-device-id]   (default: first reachable KDE Connect device)
# Only the adb device that is the KDE Connect phone is used (emulators, other phones are skipped).
# Plain `adb tcpip` connections (IP:port) are never used: they are unencrypted.

notify() { notify-send -a "KDE Connect" -i phone "Share Screen" "$1"; }
list() { adb devices | awk 'NR>1 && $2=="device" {print $1}'; }
# launched from the tray the output is discarded; send it to `journalctl --user -t kdeconnect-scrcpy`
[ -t 2 ] || exec &> >(systemd-cat -t kdeconnect-scrcpy)
echo "start"

# after a network change adb keeps listing the dead wireless transport as "device"; scrcpy would hang on it
for s in $(list | grep _adb-tls); do
    timeout 3 adb -s "$s" shell true >/dev/null 2>&1 || adb disconnect "$s" >/dev/null 2>&1
done

# "- Galaxy S25: <id> on 172.16.15.71 via LAN (paired and reachable)"
line=$(kdeconnect-cli -a | grep -F -- ": ${1:-}" | head -n1)
name=$(sed -E 's/^- (.*): [0-9a-f_]+ on .*/\1/' <<<"$line")
ip=$(sed -nE 's/.* on (([0-9]{1,3}\.){3}[0-9]{1,3}) .*/\1/p' <<<"$line")
if [ -z "$line" ]; then
    notify "No reachable KDE Connect phone."
    exit 1
fi

# KDE Connect names the phone after Android's device_name; fall back to its LAN IP if renamed
is_phone() {
    [ "$(timeout 3 adb -s "$1" shell settings get global device_name | tr -d '\r')" = "$name" ] ||
        { [ -n "$ip" ] && timeout 3 adb -s "$1" shell ip -4 addr | grep -qF " $ip/"; }
}
find_phone() { # USB first, then wireless debugging; never emulators or plain tcpip
    local s
    for s in $(list | grep -v -e '^emulator-' -e : -e _adb-tls) $(list | grep _adb-tls); do
        is_phone "$s" && { echo "$s"; return; }
    done
}

serial=$(find_phone)
# adb's own mDNS auto-connect misses phones whose adbd restarted, so connect paired services explicitly
for _ in 1 2 3 4 5; do
    [ -n "$serial" ] && break
    adb mdns services | awk '$2=="_adb-tls-connect._tcp" {print $1"."$2}' |
        xargs -r -n1 timeout 3 adb connect >/dev/null 2>&1
    sleep 1
    serial=$(find_phone)
done

if [ -z "$serial" ]; then
    notify "$name not found over adb. Plug in USB or turn on Wireless debugging. Phone visible but still failing? Pairing expired: re-pair (adb pair)."
    exit 1
fi

# uhid: the phone sees a physical keyboard and its own IME composes Hangul (sdk mode can't inject it)
scrcpy -s "$serial" --keyboard=uhid --video-codec=h265 --video-bit-rate=12M --max-fps=120 --window-title="Phone Mirror" ||
    notify "scrcpy failed on adb device '$serial'."
