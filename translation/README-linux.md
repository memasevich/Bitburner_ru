# Русификатор Bitburner 3.0.2 на Linux

Сохрани этот файл и полный ZIP русификатора **RU by memasevich** на диске или в облаке, которое переживёт переустановку Linux. В ZIP нужны папка `ru-files` и файл `install-ru.ps1`. Если они у тебя хранятся отдельно, положи их рядом. Экспорт сохранения игры можно сделать через **File → Export Save**.

## Установка

1. Установи Bitburner через Steam и закрой игру. В Steam открой **Bitburner → Управление → Просмотреть локальные файлы**. В открывшейся папке должен быть файл `resources/app.asar`.
2. Проверь в терминале `node --version`, `npx --version` и `python3 --version`. Нужны Node.js **22.12 или новее**, npm с командой `npx` и Python 3. Для первой загрузки распаковщика нужен интернет. [Документация Electron ASAR](https://github.com/electron/asar#cli)
3. Распакуй ZIP. Открой терминал в папке, где лежат `ru-files` и `install-ru.ps1`. Вставь блок целиком. Если Steam открыл другую папку игры, подставь её путь в первую строку внутри блока.

```bash
bash <<'BASH'
set -eu

game="$HOME/.local/share/Steam/steamapps/common/Bitburner"
res="$game/resources"
backup="$res/app.asar.before-ru"

if [ ! -f "$res/app.asar" ] || [ -e "$res/app" ] || [ -e "$backup" ]; then
    printf '%s\n' "Проверь путь к игре и раздел «Если установка остановилась» ниже." >&2
    exit 1
fi

for file in install-ru.ps1 ru-files/dist/ru-translation.js ru-files/dist/ru-documentation.js; do
    if [ ! -f "$file" ]; then
        printf 'Не найден %s. Открой терминал в папке распакованного русификатора.\n' "$file" >&2
        exit 1
    fi
done

tmp=$(mktemp -d "$res/.ru-install.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

npx --yes --package=@electron/asar@4.3.4 asar extract "$res/app.asar" "$tmp/app"
cp -a ru-files/dist/. "$tmp/app/dist/"

python3 - "$tmp/app" <<'PY'
import json
import re
import sys
from pathlib import Path

app = Path(sys.argv[1])
version = json.loads((app / "package.json").read_text(encoding="utf-8"))["version"]
if version != "3.0.2":
    raise SystemExit(f"Найдена Bitburner {version}. Эта инструкция проверена на файлах 3.0.2.")

index = app / "index.html"
html = index.read_text(encoding="utf-8")
vendor = re.search(r"""<script\b[^>]*\bsrc=["']?dist/vendor\.bundle\.js(?=["'\s>])[^>]*>""", html)
if not vendor:
    raise SystemExit("В index.html не найден vendor.bundle.js")

scripts = (
    '<script src="dist/ru-translation.js"></script>'
    '<script src="dist/ru-documentation.js"></script>'
)
index.write_text(html[:vendor.start()] + scripts + html[vendor.start():], encoding="utf-8")

installer = Path("install-ru.ps1").read_text(encoding="utf-8-sig")
menu = app / "menu.js"
text = menu.read_text(encoding="utf-8")
pairs = re.findall(r"^\s*'((?:label|buttonLabel): \"[^\"]+\")'\s*=\s*'([^']+)'", installer, re.M)
if not pairs:
    raise SystemExit("В install-ru.ps1 не найдены переводы верхнего меню.")
for original, translated in pairs:
    text = text.replace(original, translated)
if 'label: "Файл"' not in text:
    raise SystemExit("В menu.js не удалось перевести меню File.")
menu.write_text(text, encoding="utf-8")
PY

mv -T -- "$tmp/app" "$res/app"
mv -T -- "$res/app.asar" "$backup"
printf '%s\n' "Файлы перевода установлены. Запусти Bitburner через Steam."
BASH
```

Запусти игру через Steam. Для проверки посмотри на верхнее меню **Файл / Правка / Вид** и на пункты боковой панели. Скрипт ставит перевод интерфейса, документации и верхнего меню. Для обновления перевода скачай новый ZIP вручную.

## Если установка остановилась

- **Интерфейс английский, а в `resources` есть и `app.asar`, и `app/`.** Ранее именно такое состояние было на этой установке. Steam-версия загружала оригинальный архив. Сначала убери старую папку `app` из `resources`, сохранив её в другом месте. Если рядом есть старый `app.asar.before-ru`, перемести и его в другое место. Затем повтори установку.
- **В `resources` есть `app/` и `app.asar.before-ru`, а `app.asar` отсутствует.** Это состояние после установки. Для повторной установки сначала сделай откат.
- **После обновления Steam версия игры стала другой.** Возьми русификатор и инструкцию для этой версии. Если базовые файлы игры пропали, в Steam можно восстановить их через **Свойства → Установленные файлы → Проверить целостность файлов игры**.

## Откат

Закрой Bitburner. Открой терминал в папке игры, которую показывает Steam, и выполни команды. Они сохранят распакованный перевод под именем `app.ru-disabled` и вернут исходный архив. Если `app.ru-disabled` уже существует, сначала перемести его в другое место.

```bash
bash <<'BASH'
set -eu
cd resources
test -f app.asar.before-ru
test -d app
test ! -e app.asar
test ! -e app.ru-disabled
mv -T -- app.asar.before-ru app.asar
mv -T -- app app.ru-disabled
BASH
```
