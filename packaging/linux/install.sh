#!/bin/sh
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH
umask 022

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

usage='Usage: sudo sh ./install.sh [--setcap]'
[ "$#" -le 1 ] || fail "$usage"
case ${1-} in
    --help|-h) printf '%s\n' "$usage"; exit 0 ;;
    --setcap|'') ;;
    *) fail "$usage" ;;
esac

[ "$(id -u)" = 0 ] || fail 'Run as root (sudo sh ./install.sh).'
[ "$(uname -s)" = Linux ] || fail 'This installer requires Linux.'
CDPATH='' cd -P -- "$(dirname -- "$0")"
for file in huse-vpn huse-vpn.service; do
    [ -f "$file" ] && [ -s "$file" ] && [ ! -L "$file" ] ||
        fail "Missing or unsafe $file. Check the extracted release."
done
if [ "${1-}" = --setcap ]; then
    command -v setcap >/dev/null || fail 'Install setcap first or omit --setcap.'
fi

bin=/usr/local/bin/huse-vpn
[ ! -L "$bin" ] && [ ! -d "$bin" ] || fail "Unsafe destination: $bin"
[ -d /usr/local/bin ] || install -d -m 0755 /usr/local/bin
install -m 0755 huse-vpn /usr/local/bin/huse-vpn
if [ "${1-}" = --setcap ]; then
    setcap cap_net_admin+ep "$bin"
    printf '%s\n' 'File capability enabled for all local users; it may not reach ip.'
fi
printf 'Installed %s. Run %s --help for interactive use.\n' "$bin" "$bin"

unit=/etc/systemd/system/huse-vpn.service
if [ ! -d /etc/systemd/system ]; then
    printf '%s\n' 'No systemd unit directory. Skipping huse-vpn.service.'
elif [ -e "$unit" ] || [ -L "$unit" ]; then
    printf 'Kept existing %s. Compare with the packaged template before upgrading.\n' "$unit"
else
    install -m 0644 huse-vpn.service "$unit"
    printf 'Installed %s. Run sudo systemctl daemon-reload before use.\n' "$unit"
fi
printf '%s\n' 'No service started or enabled. No credentials written.' \
    'For systemd, configure /etc/huse-vpn/env and encrypted password.cred (docs/releases.md).'
