#!/bin/zsh
# Перерисовывает Resources/AppIcon.icns и значки сайта (site/images/icon.png, favicon.png)
# из знака в Sources/TextEnhancer/IconArt.swift.
set -euo pipefail

ROOT="${0:A:h:h}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

swiftc -O "$ROOT/Sources/TextEnhancer/IconArt.swift" "$ROOT/scripts/icon/main.swift" -o "$WORK/icongen"
"$WORK/icongen" "$WORK/AppIcon.iconset"
iconutil -c icns "$WORK/AppIcon.iconset" -o "$ROOT/Resources/AppIcon.icns"
# Логотип в шапке сайта (256 px) и favicon (64 px) — из того же набора.
cp "$WORK/AppIcon.iconset/icon_256x256.png" "$ROOT/site/images/icon.png"
cp "$WORK/AppIcon.iconset/icon_32x32@2x.png" "$ROOT/site/images/favicon.png"
echo "Готово: $ROOT/Resources/AppIcon.icns, site/images/icon.png, site/images/favicon.png"
