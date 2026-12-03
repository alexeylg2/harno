# Настройки dmgbuild для Harno.dmg: окно 600×380, Harno слева, «Программы» справа, инструкция внизу.
# build.sh передаёт: -D app=<путь к Harno.app> -D readme=<путь к Встановлення.txt> -D background=<фон .tiff>.
import os.path

app = defines["app"]
readme = defines["readme"]

format = "UDZO"
files = [app, readme]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(app, "Contents/Resources/AppIcon.icns")

background = defines["background"]
# Высота окна больше фона на заголовок и строку пути Finder: видимая часть — ровно 600×380.
window_rect = ((200, 120), (600, 440))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 112
text_size = 13
icon_locations = {
    os.path.basename(app): (160, 150),
    "Applications": (440, 150),
    os.path.basename(readme): (300, 295),
    # Служебные файлы видны, только если в Finder включён показ скрытых: уводим их из окна.
    ".background.tiff": (100, 700),
    ".VolumeIcon.icns": (250, 700),
    ".DS_Store": (400, 700),
}
