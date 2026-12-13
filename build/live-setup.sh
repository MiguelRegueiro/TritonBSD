#!/bin/sh
set -eu

ROOT="${1:-}"
PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
PKGLIST="$ROOT/usr/local/share/triton/live-pkglist"
. "$PROJECT_DIR/build/triton.env"
DESKTOP_REPO=${TRITON_DESKTOP_REPO:-$TRITON_DESKTOP_UPSTREAM}
DESKTOP_SOURCE=${TRITON_DESKTOP_SOURCE:-}
DESKTOP_REF=${TRITON_DESKTOP_REF:-$TRITON_DESKTOP_COMMIT}
DESKTOP_DEST=/usr/local/share/triton/triton-desktop
SSH_PUBLIC_KEY_FILE=${TRITON_LIVE_SSH_PUBLIC_KEY_FILE:-}
WORK_DIR=${WORK_DIR:-$PROJECT_DIR/work/live-setup}
PKG_CACHE=/var/cache/pkg

if [ -z "$ROOT" ] || [ ! -d "$ROOT" ]; then
    echo "usage: $0 /mounted/freebsd/root" >&2
    exit 1
fi

if [ "$(uname -s)" != "FreeBSD" ]; then
    echo "live-setup.sh must run on FreeBSD." >&2
    exit 1
fi

if [ "$(id -u)" -ne 0 ]; then
    echo "live-setup.sh must run as root." >&2
    exit 1
fi

if [ ! -f "$PKGLIST" ]; then
    echo "Missing live package list: $PKGLIST" >&2
    exit 1
fi

if [ -n "$SSH_PUBLIC_KEY_FILE" ]; then
    # Accept a single OpenSSH public key without authorized_keys options.
    awk 'NR != 1 || $1 !~ /^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com)$/ { exit 1 }
         END { if (NR != 1) exit 1 }' "$SSH_PUBLIC_KEY_FILE"
    ssh-keygen -lf "$SSH_PUBLIC_KEY_FILE" >/dev/null
fi

if ! command -v git >/dev/null 2>&1; then
    env ASSUME_ALWAYS_YES=yes pkg install -y git
fi
mkdir -p "$WORK_DIR"
SOURCE_WORK=$(mktemp -d "$WORK_DIR/desktop.XXXXXX")
DEVFS_MOUNTED=no
PKG_CACHE_MOUNTED=no
cleanup() {
    if [ "$PKG_CACHE_MOUNTED" = yes ]; then
        umount "$ROOT$PKG_CACHE"
    fi
    if [ "$DEVFS_MOUNTED" = yes ]; then
        umount "$ROOT/dev"
    fi
    rm -rf "$SOURCE_WORK"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

if [ -n "$DESKTOP_SOURCE" ]; then
    DESKTOP_SOURCE=$(realpath "$DESKTOP_SOURCE")
    DESKTOP_REF=${TRITON_DESKTOP_REF:-HEAD}
else
    DESKTOP_SOURCE=$SOURCE_WORK/repo
    git init -q "$DESKTOP_SOURCE"
    git -C "$DESKTOP_SOURCE" fetch --no-tags --depth 1 "$DESKTOP_REPO" "$DESKTOP_REF"
    DESKTOP_REF=FETCH_HEAD
fi

DESKTOP_COMMIT=$(git -c "safe.directory=$DESKTOP_SOURCE" -C "$DESKTOP_SOURCE" \
    rev-parse --verify "$DESKTOP_REF^{commit}")
git -c "safe.directory=$DESKTOP_SOURCE" -C "$DESKTOP_SOURCE" \
    archive --format=tar -o "$SOURCE_WORK/desktop.tar" "$DESKTOP_COMMIT"
install -d -o root -g wheel -m 0755 "$ROOT$DESKTOP_DEST"
tar -xf "$SOURCE_WORK/desktop.tar" -C "$ROOT$DESKTOP_DEST"
printf '%s\n' "$DESKTOP_COMMIT" > "$ROOT/usr/local/share/triton/desktop-commit.txt"
echo "Staged Triton Desktop $DESKTOP_COMMIT"

# The release's memstick is built without the FreeBSD C toolchain. Reuse
# Desktop's compiler entry point on the matching FreeBSD builder.
HOME="$SOURCE_WORK" TRITON_DESKTOP_DIR="$ROOT$DESKTOP_DEST" \
    TRITON_HARDWARE_OUTPUT="$SOURCE_WORK/triton-freebsd-hardware" \
    "$ROOT$DESKTOP_DEST/desktop/platforms/freebsd/.local/bin/triton-freebsd-build-hardware"
patch -d "$ROOT$DESKTOP_DEST" -p0 --forward --batch \
    < "$PROJECT_DIR/build/patches/triton-desktop-prebuilt-hardware.patch"
patch -d "$ROOT$DESKTOP_DEST" -p0 --forward --batch \
    < "$PROJECT_DIR/build/patches/triton-desktop-live-session.patch"

# Keep the development-only Rust toolchain on the builder. The live image
# carries the compiled installer and hardware bridge.
PROFILE="$ROOT$DESKTOP_DEST/installer/packages/profiles/freebsd.tsv"
awk -F '\t' '$1 ~ /^(base|core|audio|capture|terminal)$/ && NF == 2 && $2 != "rust" { print $2 }' \
    "$PROFILE" > "$SOURCE_WORK/desktop-packages"
[ -s "$SOURCE_WORK/desktop-packages" ]
sort -u "$PKGLIST" "$SOURCE_WORK/desktop-packages" > "$SOURCE_WORK/packages"

# Package scripts and Stow need the standard devices in the chroot.
mount -t devfs devfs "$ROOT/dev"
DEVFS_MOUNTED=yes

# Run pkg scripts inside the live root and keep downloaded files outside its UFS.
mkdir -p "$SOURCE_WORK/pkg-cache" "$ROOT$PKG_CACHE"
mount -t nullfs "$SOURCE_WORK/pkg-cache" "$ROOT$PKG_CACHE"
PKG_CACHE_MOUNTED=yes
rm -f "$ROOT/etc/resolv.conf"
cp -L /etc/resolv.conf "$ROOT/etc/resolv.conf"

echo "Bootstrapping pkg inside live root"
chroot "$ROOT" /usr/bin/env ASSUME_ALWAYS_YES=yes /usr/sbin/pkg bootstrap -y
chroot "$ROOT" /usr/local/sbin/pkg update -f

# linux_base-rl9 checks for the Linux ABI in the running builder kernel.
kldload -n linux64
echo "Installing Triton live packages"
df -hi "$ROOT"
if ! xargs chroot "$ROOT" /usr/local/sbin/pkg install -y < "$SOURCE_WORK/packages"; then
    df -hi "$ROOT"
    exit 1
fi
umount "$ROOT$PKG_CACHE"
PKG_CACHE_MOUNTED=no
df -hi "$ROOT"

GSETTINGS_SCHEMA_DIR=/usr/local/share/glib-2.0/schemas
if [ ! -x "$ROOT/usr/local/bin/glib-compile-schemas" ]; then
    echo "Missing GSettings schema compiler" >&2
    exit 1
fi
chroot "$ROOT" /usr/bin/env LD_LIBRARY_PATH=/usr/local/lib \
    /usr/local/bin/glib-compile-schemas "$GSETTINGS_SCHEMA_DIR"
if [ ! -s "$ROOT$GSETTINGS_SCHEMA_DIR/gschemas.compiled" ]; then
    echo "Failed to compile GSettings schemas" >&2
    exit 1
fi

# The system bus runs as messagebus and must be able to execute this helper
# to activate system services such as bsdisks.
DBUS_LAUNCH_HELPER=/usr/local/libexec/dbus-daemon-launch-helper
if [ ! -f "$ROOT$DBUS_LAUNCH_HELPER" ]; then
    echo "Missing D-Bus launch helper: $DBUS_LAUNCH_HELPER" >&2
    exit 1
fi
chroot "$ROOT" /usr/sbin/chown root:messagebus "$DBUS_LAUNCH_HELPER"
chroot "$ROOT" /bin/chmod 4750 "$DBUS_LAUNCH_HELPER"
if [ "$(chroot "$ROOT" /usr/bin/stat -f '%Su:%Sg:%Sp' "$DBUS_LAUNCH_HELPER")" != "root:messagebus:-rwsr-x---" ]; then
    echo "Invalid D-Bus launch helper ownership or mode" >&2
    exit 1
fi
if [ ! -x "$ROOT/usr/local/bin/ck-launch-session" ]; then
    echo "Missing ConsoleKit session launcher" >&2
    exit 1
fi

if [ -x "$ROOT/usr/local/bin/fish" ]; then
    touch "$ROOT/etc/shells"
    grep -qxF /usr/local/bin/fish "$ROOT/etc/shells" || echo /usr/local/bin/fish >> "$ROOT/etc/shells"
    TRITON_SHELL=/usr/local/bin/fish
else
    TRITON_SHELL=/bin/sh
fi

if ! chroot "$ROOT" /usr/sbin/pw usershow triton >/dev/null 2>&1; then
    chroot "$ROOT" /usr/sbin/pw useradd triton -u 1000 -d /home/triton -m -s "$TRITON_SHELL"
else
    chroot "$ROOT" /usr/sbin/pw usermod triton -s "$TRITON_SHELL"
fi

# The local credential also lets the live user unlock the desktop.
printf '%s\n' triton | chroot "$ROOT" /usr/sbin/pw usermod triton -h 0
if [ -n "$SSH_PUBLIC_KEY_FILE" ]; then
    install -d -o 1000 -m 0700 "$ROOT/home/triton/.ssh"
    install -o 1000 -m 0600 "$SSH_PUBLIC_KEY_FILE" "$ROOT/home/triton/.ssh/authorized_keys"
fi

for group in wheel operator video seatd realtime; do
    if chroot "$ROOT" /usr/sbin/pw groupshow "$group" >/dev/null 2>&1; then
        chroot "$ROOT" /usr/sbin/pw groupmod "$group" -m triton
    fi
done

mkdir -p "$ROOT/usr/local/etc"
cat > "$ROOT/usr/local/etc/doas.conf" <<'EOF'
permit nopass triton as root cmd /usr/local/libexec/triton-privileged
EOF
chmod 0440 "$ROOT/usr/local/etc/doas.conf"

if ! chroot "$ROOT" /usr/bin/env PATH=/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin /bin/sh -eu -c '
    version=$(pkg query "%v" hyprland)
    [ -n "$version" ] && [ "$(pkg version -t "$version" 0.55.0)" != "<" ] &&
        command -v start-hyprland >/dev/null && command -v qs >/dev/null
'; then
    echo "The live root requires Lua-capable Hyprland (0.55+) and Quickshell (qs)." >&2
    exit 1
fi

TRITON_HOME="$ROOT/home/triton"
TRITON_GID=$(chroot "$ROOT" /usr/bin/id -g triton)
as_live_user() {
    chroot -u 1000 -g "$TRITON_GID" "$ROOT" /usr/bin/env -i \
        HOME=/home/triton USER=triton LOGNAME=triton \
        PATH=/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin "$@"
}
BRIDGE_STAGE=/tmp/triton-freebsd-hardware
install -o root -g wheel -m 0555 "$SOURCE_WORK/triton-freebsd-hardware" "$ROOT$BRIDGE_STAGE"
as_live_user /usr/bin/env TRITON_FREEBSD_HARDWARE_BINARY="$BRIDGE_STAGE" \
    "$DESKTOP_DEST/install.sh" --config-only
rm -f "$ROOT$BRIDGE_STAGE"

# Confirm that the bootstrap files resolve from the eventual live home.
as_live_user /bin/sh -eu -c '
    test -r "$HOME/.config/hypr/hyprland.lua"
    test -r "$HOME/.config/quickshell/shell.qml"
    test -x "$HOME/.local/bin/triton-freebsd-hardware"
    test "$("$HOME/.local/bin/triton-platform")" = freebsd
    launcher=$(realpath "$HOME/.config/hypr/scripts/start-session-quickshell")
    test "$launcher" = "$1/compositors/hyprland/hypr/.config/hypr/scripts/start-session-quickshell"
' sh "$DESKTOP_DEST"
chroot "$ROOT" "$DESKTOP_DEST/installer/platforms/freebsd/install-privileged-helper.sh"
"$PROJECT_DIR/build/install-live-flatpak.sh" "$ROOT"
mkdir -p "$ROOT/media"
for entry in \
    'tmpfs /usr/local/etc/triton-desktop tmpfs rw,mode=0755,size=4m 0 0' \
    'tmpfs /media tmpfs rw,mode=0755,size=4m 0 0'
do
    if ! grep -Fxq "$entry" "$ROOT/etc/fstab"; then
        printf '%s\n' "$entry" >> "$ROOT/etc/fstab"
    fi
done

echo "Enabling live desktop services"
sysrc -f "$ROOT/etc/rc.conf" sshd_enable=NO
sysrc -f "$ROOT/etc/rc.conf" linux_enable=YES
sysrc -f "$ROOT/etc/rc.conf" dbus_enable=NO
sysrc -f "$ROOT/etc/rc.conf" seatd_enable=NO
sysrc -f "$ROOT/etc/rc.conf" devfs_enable=YES
sysrc -f "$ROOT/etc/rc.conf" devfs_system_ruleset=10
sysrc -f "$ROOT/etc/rc.conf" powerd_enable=YES
sysrc -f "$ROOT/etc/rc.conf" powerd_flags='-a hiadaptive -b adaptive -n adaptive'
sysrc -f "$ROOT/etc/rc.conf" kld_list="i915kms acpi_video ng_ubt ng_hci ng_l2cap ng_btsocket ext2fs fusefs"
sysrc -f "$ROOT/etc/rc.conf" wlans_rtw880=wlan0
sysrc -f "$ROOT/etc/rc.conf" create_args_wlan0="country ES regdomain ETSI"
# Automatically request DHCP for dynamically named wired adapters such as ue0.
# wlan0 keeps its explicit live configuration below and does not use this fallback.
sysrc -f "$ROOT/etc/rc.conf" ifconfig_DEFAULT="DHCP"
sysrc -f "$ROOT/etc/rc.conf" background_dhclient=YES
sysrc -f "$ROOT/etc/rc.conf" defaultroute_delay=0
# The installed system uses "WPA SYNCDHCP", but the live image has no
# persistent /etc/wpa_supplicant.conf. Bring the clone up for scanning and let
# the desktop's FreeBSD helper manage wpa_supplicant and DHCP.
sysrc -f "$ROOT/etc/rc.conf" ifconfig_wlan0="up"
sysrc -f "$ROOT/etc/rc.conf" hcsecd_enable=YES
sysrc -f "$ROOT/etc/rc.conf" bthidd_enable=YES

mkdir -p "$ROOT/boot"
touch "$ROOT/boot/loader.conf"
sed -i '' '/^hint\.hwpstate_intel\.0\.disabled=/d' "$ROOT/boot/loader.conf"
printf '%s\n' 'hint.hwpstate_intel.0.disabled="1"' >> "$ROOT/boot/loader.conf"

# The live root is read-only after boot, but dhclient needs to update DNS.
# Keep resolver state in tmpfs so Wi-Fi DHCP can provide nameservers.
rm -f "$ROOT/etc/resolv.conf"
ln -s /tmp/resolv.conf "$ROOT/etc/resolv.conf"

"$PROJECT_DIR/build/configure-live-boot.sh" "$ROOT"

TEMPLATE="$ROOT/usr/local/share/triton/live-home-template"
rm -rf "$TEMPLATE"
mkdir -p "$(dirname "$TEMPLATE")"
mv "$TRITON_HOME" "$TEMPLATE"
mkdir -p "$TRITON_HOME"
chroot "$ROOT" /usr/sbin/chown -R triton:triton /usr/local/share/triton/live-home-template /home/triton
chroot "$ROOT" /bin/chmod 755 /home/triton

echo "Triton live setup complete"
