#!/bin/sh
set -eu

ROOT=$1
DESKTOP=$2
WORK=$3
PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$PROJECT_DIR/build/triton.env"

THEME=MacTahoe-dark
SOURCE="$WORK/icons"
mkdir "$SOURCE"
git init -q "$SOURCE/repo"
git -C "$SOURCE/repo" fetch --no-tags --depth 1 "$TRITON_DESKTOP_UPSTREAM" "$TRITON_DESKTOP_ICON_COMMIT"
git -C "$SOURCE/repo" archive -o "$SOURCE/theme.tar" FETCH_HEAD "icons/$THEME"
tar -xf "$SOURCE/theme.tar" -C "$SOURCE"
test -r "$SOURCE/icons/$THEME/index.theme"

# Many of the original @2x files duplicate the 1x icons byte for byte.
# Preserve every icon name while using one UFS inode per unique file.
pkg install -y jdupes
jdupes -q -r -L "$SOURCE/icons/$THEME" > "$SOURCE/jdupes.log" 2>&1 || {
    tail -30 "$SOURCE/jdupes.log" >&2
    exit 1
}
tar -C "$SOURCE/icons" -cf "$SOURCE/theme.tar" "$THEME"
install -d "$ROOT/usr/local/share/icons"
tar -xpf "$SOURCE/theme.tar" -C "$ROOT/usr/local/share/icons"

for version in 3.0 4.0; do
    settings="$DESKTOP/configs/gtk/.config/gtk-$version/settings.ini"
    test -f "$settings"
    printf '\ngtk-icon-theme-name=%s\n' "$THEME" >> "$settings"
done
