param(
    [string]$GamePath = "",
    [switch]$Force
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Write-Info($msg) { Write-Host "[INFO] $msg" -ForegroundColor Cyan }
function Write-Ok($msg)   { Write-Host "[OK]   $msg" -ForegroundColor Green }
function Write-Warn($msg) { Write-Host "[WARN] $msg" -ForegroundColor Yellow }
function Write-Err($msg)  { Write-Host "[ERR]  $msg" -ForegroundColor Red }

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path

function Find-BitburnerPath {
    param([string]$HintPath)
    if ($HintPath -and (Test-Path (Join-Path $HintPath "bitburner.exe"))) { return (Resolve-Path $HintPath).Path }
    foreach ($candidate in @($ScriptDir, (Split-Path -Parent $ScriptDir), (Get-Location).Path)) {
        if ($candidate -and (Test-Path (Join-Path $candidate "bitburner.exe"))) { return (Resolve-Path $candidate).Path }
    }
    try {
        $reg = Get-ItemProperty -Path "HKCU:\Software\Valve\Steam" -ErrorAction SilentlyContinue
        if ($reg.SteamPath) {
            $sp = $reg.SteamPath.Replace("/", "\")
            $vdf = Join-Path $sp "steamapps\libraryfolders.vdf"
            if (Test-Path $vdf) {
                $content = Get-Content $vdf -Raw -Encoding UTF8
                foreach ($m in [regex]::Matches($content, '"path"\s+"([^"]+)"')) {
                    $bb = Join-Path ($m.Groups[1].Value.Replace("\\", "\")) "steamapps\common\Bitburner"
                    if (Test-Path (Join-Path $bb "bitburner.exe")) { return $bb }
                }
            }
            $bbMain = Join-Path $sp "steamapps\common\Bitburner"
            if (Test-Path (Join-Path $bbMain "bitburner.exe")) { return $bbMain }
        }
    } catch {}
    return $null
}

$GameDir = Find-BitburnerPath -HintPath $GamePath
if (-not $GameDir) {
    $manual = Read-Host "Введите полный путь к папке с игрой Bitburner"
    if ($manual -and (Test-Path (Join-Path $manual.Trim('"') "bitburner.exe"))) {
        $GameDir = $manual.Trim('"')
    } else {
        Write-Err "Папка с bitburner.exe не найдена."
        exit 1
    }
}

$running = Get-Process -Name "bitburner" -ErrorAction SilentlyContinue
if ($running) {
    if (-not $Force) {
        Write-Warn "Игра Bitburner сейчас запущена."
        $answer = Read-Host "Закрыть игру и продолжить удаление? Введите 'y' для подтверждения"
        if ($answer -notmatch '^(y|Y|д|Д)$') {
            Write-Err "Закройте игру вручную и запустите удаление снова."
            exit 1
        }
    }
    Write-Warn "Закрываем Bitburner..."
    $running | Stop-Process -Force
    Start-Sleep -Seconds 2
}

$ResourcesDir = Join-Path $GameDir "resources"
$AsarPath = Join-Path $ResourcesDir "app.asar"
$AsarBakPath = Join-Path $ResourcesDir "app.asar.bak"
$AppDir = Join-Path $ResourcesDir "app"
$RuBackupDir = Join-Path $AppDir ".ru-backup"

if (-not (Test-Path $ResourcesDir)) {
    Write-Err "Не найдена папка resources в '$GameDir'."
    exit 1
}

if (Test-Path $AsarPath) {
    # The current app.asar is authoritative. Do not overwrite it with an old
    # backup: after a Steam update app.asar is newer than app.asar.bak.
    if ((Test-Path $AppDir) -and (Test-Path (Join-Path $AppDir "dist\ru-translation.js"))) {
        Write-Info "Удаляю распакованную папку resources\app с переводом..."
        Remove-Item -Path $AppDir -Recurse -Force
    } elseif (Test-Path $AppDir) {
        Write-Warn "Папка resources\app не содержит файлов русификатора — оставляю её без изменений."
    }

    if (Test-Path $AsarBakPath) {
        $currentAsarHash = (Get-FileHash -Path $AsarPath -Algorithm SHA256).Hash
        $backupAsarHash = (Get-FileHash -Path $AsarBakPath -Algorithm SHA256).Hash
        if ($currentAsarHash -eq $backupAsarHash) {
            Remove-Item -Path $AsarBakPath -Force
            Write-Ok "Русификатор удалён, резервная копия совпадала с текущим app.asar и удалена."
        } else {
            Write-Warn "app.asar.bak отличается от текущего app.asar — оставляю бэкап на месте."
            Write-Ok "Русификатор удалён. Текущий app.asar не изменялся."
        }
    } else {
        Write-Ok "Русификатор удалён. Текущий app.asar не изменялся."
    }
} elseif (Test-Path $AsarBakPath) {
    # app.asar is missing because the installer unpacked the game. Restore the
    # original archive from the backup.
    Write-Info "Восстанавливаю оригинальный app.asar..."
    Move-Item -Path $AsarBakPath -Destination $AsarPath -Force
    if (Test-Path $AppDir) {
        Remove-Item -Path $AppDir -Recurse -Force
    }
    Write-Ok "Оригинальная английская версия Bitburner восстановлена!"
} elseif (Test-Path $RuBackupDir) {
    # Bitburner 3.0.1: resources\app is the original game, no app.asar exists.
    # Restore only the files changed by the installer and remove translation files.
    Write-Info "Восстанавливаю оригинальные index.html, main.js, menu.js и utils.js..."
    foreach ($name in @("index.html", "main.js", "menu.js", "utils.js")) {
        $backupFile = Join-Path $RuBackupDir $name
        $targetFile = Join-Path $AppDir $name
        if (Test-Path $backupFile) {
            Copy-Item -Path $backupFile -Destination $targetFile -Force
        }
    }

    Remove-Item -Path (Join-Path $AppDir "dist\ru-translation.js") -Force -ErrorAction SilentlyContinue
    Remove-Item -Path (Join-Path $AppDir "dist\ru-documentation.js") -Force -ErrorAction SilentlyContinue
    Remove-Item -Path (Join-Path $AppDir "dist\docs-ru") -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path (Join-Path $AppDir "dist\version.json") -Force -ErrorAction SilentlyContinue
    Remove-Item -Path (Join-Path $AppDir "updater.js") -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $RuBackupDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Ok "Русификатор удалён, оригинальные файлы Bitburner 3.0.1 восстановлены!"
} else {
    Write-Warn "Резервная копия app.asar.bak не найдена. Если нужно вернуть оригинал, используйте 'Проверить целостность файлов' в Steam."
}
