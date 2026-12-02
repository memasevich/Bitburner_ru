param(
    [string]$GamePath = ""
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Write-Info($msg) { Write-Host "[INFO] $msg" -ForegroundColor Cyan }
function Write-Ok($msg)   { Write-Host "[OK]   $msg" -ForegroundColor Green }
function Write-Warn($msg) { Write-Host "[WARN] $msg" -ForegroundColor Yellow }
function Write-Err($msg)  { Write-Host "[ERR]  $msg" -ForegroundColor Red }

Write-Host "=====================================================" -ForegroundColor Magenta
Write-Host "   Bitburner v3.0.x — Установщик русификатора (RU)   " -ForegroundColor Magenta
Write-Host "                  by memasevich                      " -ForegroundColor Magenta
Write-Host "=====================================================" -ForegroundColor Magenta
Write-Host ""

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RuFilesDir = Join-Path $ScriptDir "ru-files"

if (-not (Test-Path (Join-Path $RuFilesDir "dist\ru-translation.js"))) {
    Write-Err "Не найдена папка 'ru-files\dist\ru-translation.js' рядом со скриптом!"
    Write-Err "Убедитесь, что вы полностью распаковали ZIP-архив перед запуском."
    exit 1
}

function Find-BitburnerPath {
    param([string]$HintPath)

    if ($HintPath -and (Test-Path (Join-Path $HintPath "bitburner.exe"))) {
        return (Resolve-Path $HintPath).Path
    }

    # 1. Check current directory and parents
    foreach ($candidate in @($ScriptDir, (Split-Path -Parent $ScriptDir), (Get-Location).Path)) {
        if ($candidate -and (Test-Path (Join-Path $candidate "bitburner.exe"))) {
            return (Resolve-Path $candidate).Path
        }
    }

    # 2. Check Steam registry & libraryfolders.vdf
    $steamPaths = @()
    try {
        $reg = Get-ItemProperty -Path "HKCU:\Software\Valve\Steam" -ErrorAction SilentlyContinue
        if ($reg.SteamPath) { $steamPaths += $reg.SteamPath.Replace("/", "\") }
    } catch {}
    try {
        $reg64 = Get-ItemProperty -Path "HKLM:\SOFTWARE\WOW6432Node\Valve\Steam" -ErrorAction SilentlyContinue
        if ($reg64.InstallPath) { $steamPaths += $reg64.InstallPath }
    } catch {}

    $allLibraries = New-Object System.Collections.Generic.List[string]
    foreach ($sp in $steamPaths) {
        if (Test-Path $sp) {
            $allLibraries.Add($sp)
            $vdf = Join-Path $sp "steamapps\libraryfolders.vdf"
            if (Test-Path $vdf) {
                $content = Get-Content $vdf -Raw -Encoding UTF8
                $matches = [regex]::Matches($content, '"path"\s+"([^"]+)"')
                foreach ($m in $matches) {
                    $lib = $m.Groups[1].Value.Replace("\\", "\")
                    if (Test-Path $lib) { $allLibraries.Add($lib) }
                }
            }
        }
    }

    foreach ($lib in ($allLibraries | Select-Object -Unique)) {
        $bb = Join-Path $lib "steamapps\common\Bitburner"
        if (Test-Path (Join-Path $bb "bitburner.exe")) {
            return $bb
        }
    }

    # 3. Common fallback drives
    foreach ($drive in @("C", "D", "E", "F", "G")) {
        foreach ($sub in @(
            "Steam\steamapps\common\Bitburner",
            "Program Files (x86)\Steam\steamapps\common\Bitburner",
            "Program Files\Steam\steamapps\common\Bitburner",
            "SteamLibrary\steamapps\common\Bitburner",
            "Games\Bitburner"
        )) {
            $p = "${drive}:\$sub"
            if (Test-Path (Join-Path $p "bitburner.exe")) {
                return $p
            }
        }
    }

    return $null
}

$GameDir = Find-BitburnerPath -HintPath $GamePath

if (-not $GameDir) {
    Write-Warn "Не удалось автоматически найти папку с Bitburner."
    Write-Info "Выберите папку, в которой находится bitburner.exe..."
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
        $dialog.Description = "Выберите папку с установленной игрой Bitburner (где лежит bitburner.exe)"
        $dialog.ShowNewFolderButton = $false
        if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            if (Test-Path (Join-Path $dialog.SelectedPath "bitburner.exe")) {
                $GameDir = $dialog.SelectedPath
            }
        }
    } catch {}
}

if (-not $GameDir) {
    $manual = Read-Host "Введите полный путь к папке с игрой Bitburner"
    if ($manual -and (Test-Path (Join-Path $manual.Trim('"') "bitburner.exe"))) {
        $GameDir = $manual.Trim('"')
    } else {
        Write-Err "Папка с bitburner.exe не найдена. Установка прервана."
        exit 1
    }
}

Write-Ok "Найдена папка игры: $GameDir"

# Check if Bitburner is running
$running = Get-Process -Name "bitburner" -ErrorAction SilentlyContinue
if ($running) {
    Write-Warn "Игра Bitburner сейчас запущена. Закрываем процесс перед установкой..."
    $running | Stop-Process -Force
    Start-Sleep -Seconds 2
}

$ResourcesDir = Join-Path $GameDir "resources"
$AsarPath = Join-Path $ResourcesDir "app.asar"
$AsarBakPath = Join-Path $ResourcesDir "app.asar.bak"
$AsarUnpackedPath = Join-Path $ResourcesDir "app.asar.unpacked"
$AppDir = Join-Path $ResourcesDir "app"

if (-not (Test-Path $ResourcesDir)) {
    Write-Err "Не найдена папка resources в '$GameDir'."
    exit 1
}

# C# Asar Unpacker (no Node.js required)
$asarCode = @"
using System;
using System.IO;
using System.Text;
using System.Collections.Generic;
using System.Web.Script.Serialization;

public class AsarExtractor
{
    public static void Extract(string asarPath, string outDir)
    {
        using (var fs = new FileStream(asarPath, FileMode.Open, FileAccess.Read))
        using (var br = new BinaryReader(fs))
        {
            uint size1 = br.ReadUInt32(); // pickle size (4)
            uint headerSize = br.ReadUInt32(); // header size
            uint size2 = br.ReadUInt32(); // object pickle size
            uint jsonLen = br.ReadUInt32(); // json string length

            byte[] jsonBytes = br.ReadBytes((int)jsonLen);
            string jsonStr = Encoding.UTF8.GetString(jsonBytes);

            long payloadOffset = 8L + headerSize;

            var ser = new JavaScriptSerializer();
            ser.MaxJsonLength = int.MaxValue;
            var root = ser.Deserialize<Dictionary<string, object>>(jsonStr);

            Directory.CreateDirectory(outDir);
            ExtractNode(fs, root, outDir, payloadOffset);
        }
    }

    private static void ExtractNode(FileStream fs, Dictionary<string, object> node, string currentDir, long payloadOffset)
    {
        if (!node.ContainsKey("files")) return;
        var files = node["files"] as Dictionary<string, object>;
        if (files == null) return;

        byte[] buffer = new byte[81920];
        foreach (var kvp in files)
        {
            string name = kvp.Key;
            var entry = kvp.Value as Dictionary<string, object>;
            if (entry == null) continue;

            string targetPath = Path.Combine(currentDir, name);
            if (entry.ContainsKey("files"))
            {
                Directory.CreateDirectory(targetPath);
                ExtractNode(fs, entry, targetPath, payloadOffset);
            }
            else
            {
                if (entry.ContainsKey("unpacked") && Convert.ToBoolean(entry["unpacked"]))
                {
                    continue;
                }
                if (!entry.ContainsKey("offset") || !entry.ContainsKey("size")) continue;

                long offset = long.Parse(entry["offset"].ToString());
                int size = Convert.ToInt32(entry["size"]);

                string parent = Path.GetDirectoryName(targetPath);
                if (!string.IsNullOrEmpty(parent)) Directory.CreateDirectory(parent);

                fs.Seek(payloadOffset + offset, SeekOrigin.Begin);
                using (var outFs = new FileStream(targetPath, FileMode.Create, FileAccess.Write))
                {
                    int remaining = size;
                    while (remaining > 0)
                    {
                        int toRead = Math.Min(buffer.Length, remaining);
                        int read = fs.Read(buffer, 0, toRead);
                        if (read <= 0) break;
                        outFs.Write(buffer, 0, read);
                        remaining -= read;
                    }
                }
            }
        }
    }
}
"@

if (Test-Path $AsarPath) {
    if (-not (Test-Path $AsarBakPath)) {
        Write-Info "Создаю резервную копию app.asar -> app.asar.bak..."
        Copy-Item -Path $AsarPath -Destination $AsarBakPath -Force
    }

    if (Test-Path $AppDir) {
        Write-Info "Очистка предыдущей папки resources\app..."
        Remove-Item -Path $AppDir -Recurse -Force
    }

    Write-Info "Распаковка app.asar в resources\app (займёт 2-5 секунд)..."
    Add-Type -TypeDefinition $asarCode -ReferencedAssemblies "System.Web.Extensions"
    [AsarExtractor]::Extract($AsarPath, $AppDir)

    if (Test-Path $AsarUnpackedPath) {
        Write-Info "Копирование нативных модулей из app.asar.unpacked..."
        Copy-Item -Path (Join-Path $AsarUnpackedPath "*") -Destination $AppDir -Recurse -Force
    }

    # Disable app.asar so Electron loads resources\app instead
    Remove-Item -Path $AsarPath -Force
    Write-Ok "Игра распакована в resources\app (оригинал сохранён в app.asar.bak)."
}
elseif (Test-Path $AsarBakPath) {
    # Already unpacked previously, or user updated? Check if package.json exists in app
    if (-not (Test-Path (Join-Path $AppDir "package.json"))) {
        Write-Info "Восстановление и распаковка из app.asar.bak..."
        if (Test-Path $AppDir) { Remove-Item -Path $AppDir -Recurse -Force }
        Add-Type -TypeDefinition $asarCode -ReferencedAssemblies "System.Web.Extensions"
        [AsarExtractor]::Extract($AsarBakPath, $AppDir)
        if (Test-Path $AsarUnpackedPath) {
            Copy-Item -Path (Join-Path $AsarUnpackedPath "*") -Destination $AppDir -Recurse -Force
        }
    }
}

if (-not (Test-Path (Join-Path $AppDir "package.json"))) {
    Write-Err "В папке '$AppDir' отсутствует package.json! Возможна повреждённая установка игры."
    Write-Err "Проверьте целостность файлов игры в Steam и запустите установщик снова."
    exit 1
}

# Copy translation files
Write-Info "Копирование файлов русификатора..."
$DestDist = Join-Path $AppDir "dist"
if (-not (Test-Path $DestDist)) {
    New-Item -ItemType Directory -Path $DestDist -Force | Out-Null
}

Copy-Item -Path (Join-Path $RuFilesDir "dist\*") -Destination $DestDist -Recurse -Force
Copy-Item -Path (Join-Path $RuFilesDir "updater.js") -Destination (Join-Path $AppDir "updater.js") -Force

# Patch index.html (compatible with both quoted and unquoted attributes in 3.0.1/3.0.2)
$IndexHtmlPath = Join-Path $AppDir "index.html"
if (-not (Test-Path $IndexHtmlPath)) {
    Write-Err "Не найден файл $IndexHtmlPath!"
    exit 1
}

$indexContent = [System.IO.File]::ReadAllText($IndexHtmlPath, [System.Text.Encoding]::UTF8)
if ($indexContent -notmatch "ru-translation\.js") {
    $injection = '<script src="dist/ru-translation.js"></script><script src="dist/ru-documentation.js"></script>'
    $pattern = '(<script\b[^>]*src=["'']?dist/vendor\.bundle\.js["'']?[^>]*>)'
    if ($indexContent -match $pattern) {
        $indexContent = [regex]::Replace($indexContent, $pattern, "$injection`$1", 1)
    } elseif ($indexContent -match '</head>') {
        $indexContent = $indexContent -replace '</head>', "$injection</head>"
    } else {
        Write-Err "Не удалось найти место для вставки скриптов в index.html."
        exit 1
    }
    [System.IO.File]::WriteAllText($IndexHtmlPath, $indexContent, [System.Text.UTF8Encoding]::new($false))
    Write-Ok "index.html успешно обновлён."
} else {
    Write-Info "index.html уже содержит подключение русификатора."
}

# Patch main.js to hook updater.js safely without overwriting 3.0.2 engine code
$MainJsPath = Join-Path $AppDir "main.js"
if (Test-Path $MainJsPath) {
    $mainContent = [System.IO.File]::ReadAllText($MainJsPath, [System.Text.Encoding]::UTF8)
    $modifiedMain = $false

    if ($mainContent -notmatch 'require\(["'']\./updater["'']\)') {
        if ($mainContent -match 'const utils = require\(["'']\./utils["'']\);') {
            $mainContent = $mainContent -replace '(const utils = require\(["'']\./utils["'']\);)', "`$1`nconst updater = require(`"./updater`");"
            $modifiedMain = $true
        }
    }

    if ($mainContent -notmatch 'updater\.checkForUpdates') {
        $readyPattern = '(await storage\.restoreIfNewerExists\(window\);\s*\}\s*catch\s*\([^)]*\)\s*\{\s*log\.error\([^)]*\);\s*\}\s*\})'
        $updaterHook = @"
`$1

    setTimeout(() => {
      if (window && !window.isDestroyed()) {
        updater.checkForUpdates(window).catch((err) => {
          log.debug("[RU Updater] Uncaught error in checkForUpdates:", err);
        });
      }
    }, 1500);
"@
        if ($mainContent -match $readyPattern) {
            $mainContent = [regex]::Replace($mainContent, $readyPattern, $updaterHook, 1)
            $modifiedMain = $true
        }
    }

    if ($modifiedMain) {
        [System.IO.File]::WriteAllText($MainJsPath, $mainContent, [System.Text.UTF8Encoding]::new($false))
        Write-Ok "main.js обновлён для фонового авто-обновления перевода."
    }
}

# Patch menu.js to translate top Electron menu safely without overwriting 3.0.2 logic
$MenuJsPath = Join-Path $AppDir "menu.js"
if (Test-Path $MenuJsPath) {
    $menuContent = [System.IO.File]::ReadAllText($MenuJsPath, [System.Text.Encoding]::UTF8)
    if ($menuContent -match 'label:\s*"File"') {
        $menuReplacements = [ordered]@{
            'label: "File"' = 'label: "Файл"'
            'label: "Save Game"' = 'label: "Сохранить игру"'
            'label: "Export Save"' = 'label: "Экспорт сохранения"'
            'label: "Export Scripts"' = 'label: "Экспорт скриптов"'
            'label: "Load Last Save"' = 'label: "Загрузить последнее сохранение"'
            'label: "Load From File"' = 'label: "Загрузить из файла"'
            'buttonLabel: "Load"' = 'buttonLabel: "Загрузить"'
            'label: "Load From Steam Cloud"' = 'label: "Загрузить из Steam Cloud"'
            'label: "Auto-Save to Disk"' = 'label: "Автосохранение на диск"'
            'label: "Auto-Save to Steam Cloud"' = 'label: "Автосохранение в Steam Cloud"'
            'label: "Restore Newest on Load"' = 'label: "Восстанавливать новейшее при загрузке"'
            'label: "Open Directory"' = 'label: "Открыть папку"'
            'label: "Open Game Directory"' = 'label: "Папка игры"'
            'label: "Open Saves Directory"' = 'label: "Папка сохранений"'
            'label: "Open Logs Directory"' = 'label: "Папка логов"'
            'label: "Open Data Directory"' = 'label: "Папка данных"'
            'label: "Quit"' = 'label: "Выход"'
            'label: "Edit"' = 'label: "Правка"'
            'label: "Undo"' = 'label: "Отменить"'
            'label: "Redo"' = 'label: "Повторить"'
            'label: "Cut"' = 'label: "Вырезать"'
            'label: "Copy"' = 'label: "Копировать"'
            'label: "Paste"' = 'label: "Вставить"'
            'label: "Select All"' = 'label: "Выделить всё"'
            'label: "View"' = 'label: "Вид"'
            'label: "Fullscreen (Alt)"' = 'label: "Полный экран (Alt)"'
            'label: "Fullscreen"' = 'label: "Полный экран"'
            'label: "Zoom In (non numpad)"' = 'label: "Увеличить (без NumPad)"'
            'label: "Zoom In"' = 'label: "Увеличить"'
            'label: "Zoom Out (non numpad)"' = 'label: "Уменьшить (без NumPad)"'
            'label: "Zoom Out"' = 'label: "Уменьшить"'
            'label: "Reset Zoom (non numpad)"' = 'label: "Сбросить масштаб (без NumPad)"'
            'label: "Reset Zoom"' = 'label: "Сбросить масштаб"'
            'label: "Autohide top menu"' = 'label: "Автоскрытие верхнего меню"'
            'label: "Reloads"' = 'label: "Перезагрузка"'
            'label: "Reload && Kill All Scripts"' = 'label: "Перезагрузить и остановить все скрипты"'
            'label: "Reload"' = 'label: "Перезагрузить"'
            'label: "Debug"' = 'label: "Отладка"'
            'label: "File Log Level"' = 'label: "Уровень логов в файл"'
            'label: "Console Log Level"' = 'label: "Уровень логов в консоль"'
            'label: "Activate"' = 'label: "Активировать"'
            'label: "Delete Steam Cloud Data"' = 'label: "Удалить данные Steam Cloud"'
        }
        foreach ($kv in $menuReplacements.GetEnumerator()) {
            $menuContent = $menuContent.Replace($kv.Key, $kv.Value)
        }
        [System.IO.File]::WriteAllText($MenuJsPath, $menuContent, [System.Text.UTF8Encoding]::new($false))
        Write-Ok "menu.js переведён на русский язык."
    }
}

Write-Host ""
Write-Host "=====================================================" -ForegroundColor Green
Write-Host "   Русификатор Bitburner успешно установлен!         " -ForegroundColor Green
Write-Host "   Теперь можете запускать игру через Steam.         " -ForegroundColor Green
Write-Host "=====================================================" -ForegroundColor Green
