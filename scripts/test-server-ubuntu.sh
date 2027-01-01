#!/bin/bash
# On a fresh Linux runner, exercise only this run's packages, with a private socket and data folder.
set -euo pipefail
umask 077
[[ $(uname -m) == x86_64 && -r /dev/kvm && -w /dev/kvm ]]
cd "${1:?Pass the folder containing both Server trial archives}"
for file in Noodle-Server{,-Computer}-linux-x86_64.tar.gz; do
    sha256sum -c "$file.sha256"
done
work=$(mktemp -d "$HOME/ubuntu.XXXXXXXX")
config="$work/settings.yaml"
computer() { "$work/ncomputerd/ncomputer" --config "$config" "$@"; }
cleanup() {
    if [[ -n ${daemon:-} ]]; then
        if kill -0 "$daemon" 2>/dev/null; then
            computer stop --computer Trial >/dev/null 2>&1 || true
            kill "$daemon" 2>/dev/null || true
            wait "$daemon" || true
        fi
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
tar -C "$work" -xzf Noodle-Server-Computer-linux-x86_64.tar.gz
qemu="$work/ncomputerd/runtime/bin/qemu-system-x86_64"
echo "$(cat "$qemu.noodle-v2.sha256")  $qemu" | sha256sum -c -
"$work/ncomputerd/ncomputerd" --version
df -h "$work"
printf 'data: %s/data\nsocket: %s/test.sock\nclients: []\nopenh264: false\n' "$work" "$work" > "$config"
"$work/ncomputerd/ncomputerd" --config "$config" &
daemon=$!
for _ in {1..30}; do
    [[ -S $work/test.sock ]] && break
    kill -0 "$daemon"
    sleep 1
done
computer create --template ubuntu-24.04 --name Trial
ready() {
    local state
    for _ in {1..240}; do
        state=$(computer list --json | python3 -c 'import json,sys
print(next((c["state"] for c in json.load(sys.stdin)["computers"] if c["name"] == "Trial"), "missing"))')
        echo "$state"
        case "$state" in
            Running) return 0 ;;
            missing|*ail*|*rror*|*attention*|Stopped) return 1 ;;
        esac
        sleep 10
    done
    return 1
}
# Match a result the echoed command cannot contain. Check the operating system and network from inside the guest.
check_guest() {
    local terminal command answer
    for _ in {1..30}; do
        if terminal=$(computer open --computer Trial --json | python3 -c 'import json,sys;print(json.load(sys.stdin)["terminalID"])'); then
            break
        fi
        sleep 5
    done
    [[ -n $terminal ]]
    command=$(cat <<'GUEST'
. /etc/os-release && getent hosts archive.ubuntu.com && python3 -c 'import urllib.request; assert urllib.request.urlopen("https://archive.ubuntu.com/ubuntu/dists/noble/InRelease",timeout=20).read(32)' && printf 'NOODLE-%s-%s-%s\n' "$ID" "$VERSION_ID" "$(uname -m)"
GUEST
)
    computer write --computer Trial --terminal "$terminal" --text "$command" >/dev/null
    for _ in {1..24}; do
        answer=$(computer read --computer Trial --terminal "$terminal")
        if [[ $answer == *NOODLE-ubuntu-24.04-x86_64* ]]; then
            echo "Ubuntu 24.04 x86_64 answered and downloaded data over HTTPS."
            computer close --computer Trial --terminal "$terminal"
            return 0
        fi
        sleep 3
    done
    echo "No expected Ubuntu response." >&2
    return 1
}
ready
check_guest
computer stop --computer Trial
computer start --computer Trial
ready
check_guest
