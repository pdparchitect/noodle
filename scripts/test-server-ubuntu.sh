#!/bin/bash
# On a fresh Linux runner, exercise only this run's packages, with a private socket and data folder.
set -euo pipefail
umask 077
[[ $(uname -m) == x86_64 ]]
# Check the actual open, since read/write mode bits alone do not prove the runner can use KVM.
check_kvm() {
    echo "KVM access $1 as $(id -un), group $(id -gn)"
    stat -c '%n inode=%i owner=%U group=%G mode=%a' /dev/kvm || return 1
    getfacl -p /dev/kvm || true
    python3 -c 'import os; os.close(os.open("/dev/kvm", os.O_RDWR))' || return 1
    echo "KVM opened read/write."
}
if [[ ${1:-} == --preflight ]]; then
    check_kvm "in preflight"
    exit 0
fi
check_kvm "before installation"
cd "${1:?Pass the folder containing both Server trial archives}"
for file in Noodle-Server{,-Computer}-linux-x86_64.tar.gz; do
    sha256sum -c "$file.sha256"
done
work=$(mktemp -d "$HOME/ubuntu.XXXXXXXX")
config="$work/settings.yaml"
listeners=()
computer() { "$work/ncomputerd/ncomputer" --config "$config" "$@"; }
cleanup() {
    local status=$?
    if (( status != 0 )); then
        if [[ -n ${daemon:-} ]]; then ps -p "$daemon" -o euser,egroup,comm || true; fi
        check_kvm "after failure" >&2 || echo "::error::The runner cannot open /dev/kvm after failure." >&2
    fi
    kill "${listeners[@]}" 2>/dev/null || true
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
# One file on two addresses: a guest may reach the host's network address, never what listens on its loopback alone.
lan=$(hostname -I | awk '{print $1}')
[[ -n $lan ]]
mkdir "$work/served"
echo noodle-trial > "$work/served/check"
for address in 127.0.0.1 "$lan"; do
    python3 -m http.server 18473 --bind "$address" --directory "$work/served" >/dev/null 2>&1 &
    listeners+=($!)
done
sleep 2
served() {
    for address in 127.0.0.1 "$lan"; do
        [[ $(curl --noproxy '*' -fsS --max-time 5 "http://$address:18473/check") == noodle-trial ]] || return 1
    done
}
served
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
. /etc/os-release && getent hosts archive.ubuntu.com && python3 -c 'import urllib.request; assert urllib.request.urlopen("https://archive.ubuntu.com/ubuntu/dists/noble/InRelease",timeout=20).read(32)' && fetch() { python3 -c 'import sys, urllib.request; assert urllib.request.urlopen(sys.argv[1],timeout=10).read() == b"noodle-trial\n"' "$1"; } && fetch http://HOST_ADDRESS:18473/check && ! fetch http://10.0.2.2:18473/check 2>/dev/null && printf 'NOODLE-%s-%s-%s\n' "$ID" "$VERSION_ID" "$(uname -m)"
GUEST
)
    command=${command//HOST_ADDRESS/$lan}
    computer write --computer Trial --terminal "$terminal" --text "$command" >/dev/null
    for _ in {1..24}; do
        answer=$(computer read --computer Trial --terminal "$terminal")
        if [[ $answer == *NOODLE-ubuntu-24.04-x86_64* ]]; then
            echo "Ubuntu 24.04 x86_64 answered, downloaded data over HTTPS and could not reach the host's loopback."
            computer close --computer Trial --terminal "$terminal"
            # The guest's refusal counts only while both addresses still answer here.
            served || return 1
            return 0
        fi
        sleep 3
    done
    echo "No expected Ubuntu response. It said:" >&2
    printf "%s\n" "$answer" >&2
    return 1
}
ready
check_guest
computer stop --computer Trial
check_kvm "before restart"
computer start --computer Trial
ready
check_guest
