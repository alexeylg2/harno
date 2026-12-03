#!/bin/zsh
# Собирает универсальный (Apple Silicon + Intel) Harno.app.
#   --install  поставить в /Applications и запустить
#   --zip      упаковать в dist/ вместе с инструкцией, чтобы передать тестировщику
#   --dmg      собрать dist/Harno <версия> (<сборка>).dmg: окно «перетащите в Программы» и инструкция
#   --notarize нотаризовать у Apple (только с подписью Developer ID; так собирает release.sh) — и приложение, и DMG
set -euo pipefail

ROOT="${0:A:h:h}"
APP_NAME="Harno"
BUILD_DIR="$HOME/Library/Caches/TextEnhancer-build/app"
APP="$BUILD_DIR/$APP_NAME.app"
INSTALL=false
ZIP=false
NOTARIZE=false
DMG=false
for arg in "$@"; do
    case "$arg" in
        --install) INSTALL=true ;;
        --zip) ZIP=true ;;
        --dmg) DMG=true ;;
        --notarize) NOTARIZE=true ;;
        *) echo "Неизвестный флаг: $arg (есть --install, --zip, --dmg и --notarize)" >&2; exit 1 ;;
    esac
done

cd "$ROOT"
# Промежуточные файлы сборки держим вне папки проекта: она может синхронизироваться через облако.
SCRATCH="$HOME/Library/Caches/TextEnhancer-build"
# Обе архитектуры одной сборкой: на выходе сразу универсальный бинарник.
ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}" --scratch-path "$SCRATCH"
BINARY="$(swift build -c release "${ARCHS[@]}" --scratch-path "$SCRATCH" --show-bin-path)/TextEnhancer"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/TextEnhancer"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
# Номер сборки — число коммитов: растёт с каждым изменением и не требует ручной правки.
BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 0)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$APP/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[[ -f "$ROOT/Resources/AppIcon.icns" ]] && cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"
# Переводы интерфейса. Ключи — русские строки из кода, поэтому ru.lproj почти пуст.
for LPROJ in "$ROOT"/Resources/*.lproj(N); do cp -R "$LPROJ" "$APP/Contents/Resources/"; done

# Стабильная подпись нужна, чтобы macOS не сбрасывала разрешение Accessibility после пересборки.
# Сертификат: Developer ID (его принимает нотаризация), а если его нет — Apple Development.
# CODESIGN_IDENTITY задаёт сертификат явно — например, для переходного релиза старой подписью.
IDENTITIES="$(security find-identity -v -p codesigning)"
IDENTITY="${CODESIGN_IDENTITY:-$(awk -F'"' '/Developer ID Application/ {print $2; exit}' <<<"$IDENTITIES")}"
IDENTITY="${IDENTITY:-$(awk -F'"' '/Apple Development/ {print $2; exit}' <<<"$IDENTITIES")}"
if [[ -n "$IDENTITY" ]]; then
    # --timestamp: метка времени Apple, без неё нотаризация сборку не примет.
    codesign --force --deep --options runtime --timestamp --sign "$IDENTITY" "$APP"
    echo "Подписано: $IDENTITY"
else
    codesign --force --deep --sign - "$APP"
    echo "Подписано ad-hoc: после каждой пересборки разрешение Accessibility придётся выдавать заново"
fi
echo "Версия $VERSION ($BUILD), архитектуры: $(lipo -archs "$APP/Contents/MacOS/TextEnhancer")"

DEVELOPER_ID=false
[[ "$IDENTITY" == "Developer ID Application"* ]] && DEVELOPER_ID=true
if $NOTARIZE; then
    if $DEVELOPER_ID; then
        # Apple проверяет сборку, а штамп внутри приложения убирает предупреждение macOS при первом запуске —
        # даже без интернета. Вход для notarytool — в Связке ключей, профиль harno
        # (один раз: xcrun notarytool store-credentials harno --apple-id … --team-id …).
        NOTARY_ZIP="$SCRATCH/notarize.zip"
        rm -f "$NOTARY_ZIP"
        ditto -c -k --keepParent "$APP" "$NOTARY_ZIP"
        xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile harno --wait
        rm -f "$NOTARY_ZIP"
        xcrun stapler staple "$APP"
        echo "Нотаризовано"
    else
        echo "Без нотаризации: сертификат не Developer ID ($IDENTITY)"
    fi
fi

if $ZIP; then
    NAME="$APP_NAME $VERSION ($BUILD)"
    STAGE="$SCRATCH/dist/$NAME"
    rm -rf "$STAGE" && mkdir -p "$STAGE" "$ROOT/dist"
    ditto "$APP" "$STAGE/$APP_NAME.app"
    cp "$ROOT/scripts/Встановлення.txt" "$STAGE/"
    # ditto сохраняет подпись и атрибуты; Finder-архиватор и zip -r могут её повредить.
    rm -f "$ROOT/dist/$NAME.zip"
    ditto -c -k --sequesterRsrc --keepParent "$STAGE" "$ROOT/dist/$NAME.zip"
    rm -rf "$STAGE"
    echo "Архив для тестировщика: $ROOT/dist/$NAME.zip"
fi

if $DMG; then
    # Окно DMG со стрелкой «Harno → Программы» собирает dmgbuild — без Finder и AppleScript.
    # Он живёт в своём окружении Python в кэше сборки и ставится сам при первой сборке DMG.
    VENV="$SCRATCH/dmgbuild-venv"
    if [[ ! -x "$VENV/bin/dmgbuild" ]]; then
        python3 -m venv "$VENV"
        "$VENV/bin/pip" install -q "dmgbuild==1.6.7"
    fi
    BACKGROUND="$SCRATCH/dmg-background.tiff"
    tiffutil -cathidpicheck "$ROOT/scripts/dmg/background.png" "$ROOT/scripts/dmg/background@2x.png" -out "$BACKGROUND" 2>/dev/null
    DMG_PATH="$ROOT/dist/$APP_NAME $VERSION ($BUILD).dmg"
    mkdir -p "$ROOT/dist"
    rm -f "$DMG_PATH"
    "$VENV/bin/dmgbuild" -s "$ROOT/scripts/dmg/settings.py" -D app="$APP" -D readme="$ROOT/scripts/Встановлення.txt" \
        -D background="$BACKGROUND" "$APP_NAME" "$DMG_PATH"
    if [[ -n "$IDENTITY" ]]; then
        codesign --force --timestamp --sign "$IDENTITY" "$DMG_PATH"
    fi
    # Приложение внутри уже со штампом; свой штамп нужен и самому DMG, иначе macOS проверяет его по сети.
    if $NOTARIZE && $DEVELOPER_ID; then
        xcrun notarytool submit "$DMG_PATH" --keychain-profile harno --wait
        xcrun stapler staple "$DMG_PATH"
    fi
    echo "Образ диска: $DMG_PATH"
fi

if $INSTALL; then
    pkill -x TextEnhancer 2>/dev/null || true
    rm -rf "/Applications/$APP_NAME.app"
    rm -rf "/Applications/Text Enhancer.app" # копия под прежним названием, иначе в «Программах» их будет две
    ditto "$APP" "/Applications/$APP_NAME.app"
    open "/Applications/$APP_NAME.app"
    echo "Установлено в /Applications/$APP_NAME.app"
elif ! $ZIP && ! $DMG; then
    echo "Готово: $APP"
fi
