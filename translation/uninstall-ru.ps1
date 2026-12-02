param(
    [string]$GamePath = ""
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
    Write-Warn "Закрываем Bitburner..."
    $running | Stop-Process -Force
    Start-Sleep -Seconds 2
}

$ResourcesDir = Join-Path $GameDir "resources"
$AsarPath = Join-Path $ResourcesDir "app.asar"
$AsarBakPath = Join-Path $ResourcesDir "app.asar.bak"
$AppDir = Join-Path $ResourcesDir "app"

if (Test-Path $AsarBakPath) {
    Write-Info "Восстанавливаю оригинальный app.asar..."
    Move-Item -Path $AsarBakPath -Destination $AsarPath -Force
    if (Test-Path $AppDir) {
        Remove-Item -Path $AppDir -Recurse -Force
    }
    Write-Ok "Оригинальная английская версия Bitburner восстановлена!"
} else {
    Write-Warn "Резервная копия app.asar.bak не найдена. Если нужно вернуть оригинал, используйте 'Проверить целостность файлов' в Steam."
}
