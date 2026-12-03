#!/bin/zsh
# Публикует страницу site/ на GitHub Pages — в публичный репозиторий, из которого GitHub раздаёт сайт:
#   ./scripts/deploy-site.sh                  — коммит «Update site»
#   ./scripts/deploy-site.sh "Fix typo"       — свой текст коммита
# В репозиторий попадает только то, что нужно странице: index.html, install.sh (установка из Терминала),
# скриншоты .webp и значки.
# Полноэкранные снимки (site/ua, site/en), PNG и рабочие файлы остаются здесь.
# Свой адрес сайта — в файле site/CNAME (одна строка, например harno.tehnokrat.ua);
# создавайте его, только когда DNS-запись уже работает, иначе github.io начнёт перенаправлять в никуда.
set -euo pipefail

ROOT="${0:A:h:h}"
REPO="alexeylg2/text-enhancer-site"
SITE="$ROOT/site"
MESSAGE="${1:-Update site}"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT

git clone -q "https://github.com/$REPO.git" "$WORK/repo" 2>/dev/null
cd "$WORK/repo"
# Собираем содержимое заново, чтобы удалённые здесь файлы исчезли и с сайта.
find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +

mkdir -p images/ua images/en
cp "$SITE/index.html" "$SITE/install.sh" .
cp "$SITE/images/icon.png" "$SITE/images/favicon.png" images/
cp "$SITE"/images/ua/*.webp images/ua/
cp "$SITE"/images/en/*.webp images/en/
touch .nojekyll # отдавать файлы как есть, без обработки Jekyll
[[ -f "$SITE/CNAME" ]] && cp "$SITE/CNAME" .

git add -A
if git diff --cached --quiet; then
    echo "Сайт уже актуален."
    exit 0
fi
git commit -q -m "$MESSAGE" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
git push -q origin HEAD:main
echo "Опубликовано: https://github.com/$REPO"
