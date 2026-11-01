#!/usr/bin/env bash
# Builds Sonda-Linux.AppImage from Flutter's release bundle: one file that
# opens on any recent desktop Linux without installing anything. It carries
# libmpv (sound, video, the fusion's encoder) and whatever libmpv needs that
# a desktop may lack; the base system and the desktop's own libraries (glibc,
# GTK, X11/Wayland, OpenGL, the sound server) come from the system.
#
# Run from the repository root after `flutter build linux --release`. A
# `whisper-cli` in the root (automatic lyrics) goes in too.
set -euo pipefail

BUNDLE=build/linux/x64/release/bundle
APPDIR=build/AppDir
OUT=${1:-Sonda-Linux.AppImage}

rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/lib"
cp -a "$BUNDLE/." "$APPDIR/usr/bin/"
if [ -f whisper-cli ]; then
  mkdir -p "$APPDIR/usr/bin/whisper"
  cp whisper-cli "$APPDIR/usr/bin/whisper/"
fi

# What every desktop has: left out (bundling them breaks more than it fixes).
EXCLUDE='^(ld-linux|libc\.|libm\.|libdl\.|libpthread|librt\.|libresolv|libutil|libnsl|libgcc_s|libstdc\+\+|libX|libxcb|libxkb|libwayland|libGL|libEGL|libGLX|libGLdispatch|libOpenGL|libdrm|libgbm|libasound|libpulse|libjack|libpipewire|libgtk|libgdk|libglib|libgobject|libgio|libgmodule|libgthread|libpango|libcairo|libharfbuzz|libfontconfig|libfreetype|libatk|libatspi|libepoxy|libdbus|libsystemd|libudev|libz\.|libexpat|libuuid|libblkid|libmount|libselinux|libffi|libpcre|libgcrypt|libgpg-error|liblzma|libbz2|libcap)'

copy_deps() {
  for lib in $(ldd "$1" | awk '/=> \//{print $3}'); do
    name=$(basename "$lib")
    [[ "$name" =~ $EXCLUDE ]] && continue
    [ -e "$APPDIR/usr/lib/$name" ] && continue
    [ -e "$APPDIR/usr/bin/lib/$name" ] && continue
    cp -L "$lib" "$APPDIR/usr/lib/"
  done
}

MPV=$(ldconfig -p | awk '/libmpv\.so\.[0-9]+ /{print $NF; exit}')
if [ -z "$MPV" ]; then
  echo "No se encontró libmpv (apt install libmpv-dev)" >&2
  exit 1
fi
cp -L "$MPV" "$APPDIR/usr/lib/"
ln -sf "$(basename "$MPV")" "$APPDIR/usr/lib/libmpv.so"
copy_deps "$MPV"
# The app and its plugins (tray icon, global shortcuts...).
copy_deps "$APPDIR/usr/bin/sonda"
# libdartjni is Java glue that only Android uses: its libjvm is not needed.
for f in "$APPDIR"/usr/bin/lib/*.so; do
  [ "$(basename "$f")" = libdartjni.so ] && continue
  copy_deps "$f"
done

cat > "$APPDIR/AppRun" <<'RUN'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
export LD_LIBRARY_PATH="$HERE/usr/lib:$HERE/usr/bin/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$HERE/usr/bin/sonda" "$@"
RUN
chmod +x "$APPDIR/AppRun"

cat > "$APPDIR/sonda.desktop" <<'DESK'
[Desktop Entry]
Type=Application
Name=Sonda
Comment=Tu música, sin conexión
Exec=sonda %F
Icon=sonda
Categories=AudioVideo;Audio;Player;
Terminal=false
DESK
cp assets/icon/icon.png "$APPDIR/sonda.png"
ln -sf sonda.png "$APPDIR/.DirIcon"

# APPDIR_ONLY=1: stop here (to try the folder without packing it).
if [ "${APPDIR_ONLY:-}" = 1 ]; then
  echo "Carpeta lista: $APPDIR"
  exit 0
fi
if [ ! -x build/appimagetool ]; then
  curl -fsSL --retry 4 -o build/appimagetool \
    https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage
  chmod +x build/appimagetool
fi
ARCH=x86_64 APPIMAGE_EXTRACT_AND_RUN=1 build/appimagetool --no-appstream "$APPDIR" "$OUT"
echo "Hecho: $OUT ($(du -h "$OUT" | cut -f1))"
