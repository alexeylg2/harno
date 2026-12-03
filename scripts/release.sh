#!/bin/zsh
# Публикует текущую версию в публичный репозиторий сборок, откуда её скачивают сотрудники:
#   ./scripts/release.sh                     — «What's new» из заголовков коммитов с прошлого релиза
#   ./scripts/release.sh "- Fixed …"         — свой текст; описание релиза на GitHub — по-английски
# Файлы всегда называются Harno.dmg и Harno.zip, поэтому ссылки на последнюю версию не меняются:
#   …/releases/latest/download/Harno.dmg — для сайта: окно «перетащите в Программы»;
#   …/releases/latest/download/Harno.zip — для встроенного обновления и install.sh.
set -euo pipefail

ROOT="${0:A:h:h}"
REPO="alexeylg2/text-enhancer-releases"
ASSET="Harno.zip"
DMG_ASSET="Harno.dmg"
cd "$ROOT"

# Номер сборки — число коммитов, поэтому публикуем только закоммиченное состояние.
if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    echo "Есть незакоммиченные изменения — закоммитьте их, чтобы номер сборки соответствовал коду." >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
BUILD="$(git rev-list --count HEAD)"
TAG="v$VERSION-$BUILD"
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
    echo "Релиз $TAG уже опубликован." >&2
    exit 1
fi

./scripts/build.sh --zip --dmg --notarize
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cp "$ROOT/dist/Harno $VERSION ($BUILD).zip" "$WORK/$ASSET"
cp "$ROOT/dist/Harno $VERSION ($BUILD).dmg" "$WORK/$DMG_ASSET"

# Что нового: свой текст или заголовки коммитов с прошлого релиза (его отмечает локальная метка release-*).
PREVIOUS="$(git tag --list 'release-*' --sort=-creatordate | head -1)"
if [[ $# -gt 0 ]]; then
    CHANGES="$1"
elif [[ -n "$PREVIOUS" ]]; then
    CHANGES="$(git log --format='- %s' "$PREVIOUS..HEAD")"
else
    CHANGES="First public release."
fi

cat > "$WORK/notes.md" <<NOTES
**Download:** [$DMG_ASSET](https://github.com/$REPO/releases/download/$TAG/$DMG_ASSET) · macOS 14 or later, Apple Silicon and Intel

### What's new
$CHANGES

### Install
1. Open Harno.dmg and drag Harno to Applications. If you're updating, quit the app first: menu bar icon → Quit.
2. Open Harno from Applications. It's notarized by Apple, so macOS only asks whether to open an app downloaded from the internet — click **Open**.
3. Turn on Harno in Privacy & Security → Accessibility, then connect a model: start LM Studio or Ollama, or add an API key in Settings → Models.

Already have Harno? Use **Update** in Settings → General or in the menu bar menu: the app downloads the new version and relaunches, keeping your settings, keys and permissions.
NOTES

gh release create "$TAG" "$WORK/$DMG_ASSET" "$WORK/$ASSET" --repo "$REPO" --title "Harno $VERSION ($BUILD)" --notes-file "$WORK/notes.md"
git tag "release-$TAG"
git push -q origin "release-$TAG"
echo "Опубликовано: https://github.com/$REPO/releases/tag/$TAG"
echo "Постоянные ссылки: https://github.com/$REPO/releases/latest/download/$DMG_ASSET и …/$ASSET"
