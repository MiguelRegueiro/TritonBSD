#!/bin/sh
set -eu

ROOT=$1
PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$PROJECT_DIR/build/triton.env"

# Build in the native FreeBSD VM. The memstick omits the compiler toolchain.
pkg install -y linux-rl9-devtools e2fsprogs bison
service linux onestart

BUILD_USER=$(pw usershow -u 1000 2>/dev/null | cut -d: -f1)
if [ -z "$BUILD_USER" ]; then
    BUILD_USER=triton-flatpak-builder
    pw useradd "$BUILD_USER" -u 1000 -m -s /bin/sh
fi

SOURCE=$(mktemp -d /var/tmp/triton-flatpak.XXXXXX)
trap 'rm -rf "$SOURCE"' EXIT
trap 'exit 1' HUP INT TERM
git init -q "$SOURCE"
git -C "$SOURCE" fetch --no-tags --depth 1 "$TRITON_FLATPAK_UPSTREAM" "$TRITON_FLATPAK_COMMIT"
git -C "$SOURCE" checkout --detach FETCH_HEAD
chown -R "$BUILD_USER" "$SOURCE"
(
    cd "$SOURCE"
    env DOAS_USER="$BUILD_USER" ./scripts/install.sh --verbose
)

install -d "$ROOT/usr/local/share/licenses" "$ROOT/usr/local/etc/rc.d"
for entry in bin/flatpak libexec/freebsd-flatpak share/licenses/freebsd-flatpak \
    etc/rc.d/freebsd_flatpak_secure_launch
do
    cp -pR "/usr/local/$entry" "$ROOT/usr/local/$entry"
done

# Insulate the guest from the builder's loader and verify the installed libraries.
chroot "$ROOT" /bin/sh -eu -c '
    dependencies=$(ldd /usr/local/bin/flatpak)
    printf "%s\n" "$dependencies"
    if printf "%s\n" "$dependencies" | grep -q "not found"; then exit 1; fi
    test -u /usr/local/libexec/freebsd-flatpak/secure-mount
    test -u /usr/local/libexec/freebsd-flatpak/secure-launch
'

TRITON_GID=$(chroot "$ROOT" /usr/bin/id -g triton)
as_live_user() {
    chroot -u 1000 -g "$TRITON_GID" "$ROOT" /usr/bin/env -i \
        HOME=/home/triton USER=triton LOGNAME=triton \
        PATH=/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin "$@"
}

for app in app.zen_browser.zen org.localsend.localsend_app; do
    echo "Installing $app and its runtime into the live image"
    as_live_user /usr/local/bin/flatpak install -y flathub "$app"
    as_live_user /usr/local/bin/flatpak info "$app"
    as_live_user /bin/test -r "/home/triton/.local/share/applications/$app.desktop"
done

# Preserve deployment paths in app records and XDG exports. At boot unionfs
# places this store beneath a writable directory at its original path.
LIVE_STORE=/home/triton/.local/share/freebsd-flatpak
mv "$ROOT$LIVE_STORE" "$ROOT/usr/local/share/triton/live-flatpak-store"
install -d -o 1000 -g "$TRITON_GID" -m 0755 "$ROOT$LIVE_STORE"
rm -rf "$ROOT/home/triton/.cache/freebsd-flatpak"
printf '%s\n' "$TRITON_FLATPAK_COMMIT" > "$ROOT/usr/local/share/triton/flatpak-commit.txt"
df -hi "$ROOT"
