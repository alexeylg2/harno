#!/bin/zsh
# Выкладывает снимок кода в публичный репозиторий: одним коммитом «Harno <версия> (<сборка>)».
# История рабочего репозитория (и адрес автора в ней) остаётся закрытой; внутренние файлы не выкладываются.
#   ./scripts/publish-source.sh          подготовить снимок и показать, что изменится (ничего не отправляет)
#   ./scripts/publish-source.sh --push   то же и отправить в публичный репозиторий
set -euo pipefail

ROOT="${0:A:h:h}"
PUBLIC_REPO="alexeylg2/harno"
# Автор публичных коммитов — служебный адрес GitHub, не личная почта.
AUTHOR_NAME="Harno"
AUTHOR_EMAIL="190130057+alexeylg2@users.noreply.github.com"
# Не для публикации: навыки и заметки Claude с инфраструктурой, внутренний план сайта, статистика.
EXCLUDE=(.claude site/PLAN.md scripts/stats.sh)

PUSH=false
for arg in "$@"; do
    case "$arg" in
        --push) PUSH=true ;;
        *) echo "Неизвестный флаг: $arg (есть --push)" >&2; exit 1 ;;
    esac
done

cd "$ROOT"
[[ -z "$(git status --porcelain --untracked-files=no)" ]] || { echo "Есть незакоммиченные изменения — выкладываем только закоммиченное" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
BUILD="$(git rev-list --count HEAD)"

WORK="$HOME/Library/Caches/TextEnhancer-build/public-source"
if [[ -d "$WORK/.git" ]]; then
    git -C "$WORK" fetch -q origin 2>/dev/null || true
    if git -C "$WORK" rev-parse -q --verify origin/main >/dev/null; then
        git -C "$WORK" reset -q --hard origin/main
    fi
elif gh repo view "$PUBLIC_REPO" >/dev/null 2>&1 && [[ -n "$(gh api "repos/$PUBLIC_REPO/commits?per_page=1" --jq '.[0].sha' 2>/dev/null)" ]]; then
    rm -rf "${WORK:?}"
    gh repo clone "$PUBLIC_REPO" "$WORK" -- -q
else
    # Первая выкладка: пустой репозиторий.
    rm -rf "${WORK:?}"
    mkdir -p "$WORK"
    git -C "$WORK" init -q -b main
fi
# Пустой репозиторий: первая ветка — main, что бы ни было в настройках git.
git -C "$WORK" rev-parse -q --verify HEAD >/dev/null || git -C "$WORK" symbolic-ref HEAD refs/heads/main

# Снимок — только то, что в git (git archive), без исключений; всё прежнее в публичной копии заменяется.
find "$WORK" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
git archive HEAD | tar -x -C "$WORK"
for excluded in "${EXCLUDE[@]}"; do rm -rf "${WORK:?}/$excluded"; done

git -C "$WORK" add -A
if git -C "$WORK" diff --cached --quiet; then
    echo "Публичный код уже совпадает с $VERSION ($BUILD)"
    exit 0
fi
git -C "$WORK" -c user.name="$AUTHOR_NAME" -c user.email="$AUTHOR_EMAIL" \
    commit -q -m "Harno $VERSION ($BUILD)"
git -C "$WORK" show --stat --format='%s' HEAD | tail -3
echo "Снимок: $WORK"

if $PUSH; then
    gh repo view "$PUBLIC_REPO" >/dev/null 2>&1 || {
        echo "Нет репозитория $PUBLIC_REPO — создайте его: gh repo create $PUBLIC_REPO --public" >&2; exit 1; }
    git -C "$WORK" remote get-url origin >/dev/null 2>&1 ||
        git -C "$WORK" remote add origin "https://github.com/$PUBLIC_REPO.git"
    git -C "$WORK" push -q origin main
    echo "Опубликовано: https://github.com/$PUBLIC_REPO"
else
    echo "Не отправлено. Отправить: ./scripts/publish-source.sh --push"
fi
