# Собирает гифку из кадров PNG (0001.png, 0002.png, …) через ffmpeg.
# Два прохода: палитра (palettegen, stats_mode=diff) → гифка (paletteuse, bayer 5).
# Если файл больше MaxMB — пересобирает поуже и/или с меньшим fps, до 4 попыток.
#
#   powershell -File tools\gif.ps1 -Frames <папка> -Out docs\hero.gif
#
# Windows PowerShell 5.1.
param(
    [Parameter(Mandatory = $true)][string]$Frames,
    [Parameter(Mandatory = $true)][string]$Out,
    [int]$Fps = 25,
    [int]$Width = 720,
    [double]$MaxMB = 3,
    [int]$Loop = 0
)

$ErrorActionPreference = 'Stop'

if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) {
    Write-Error 'Нужен ffmpeg: winget install Gyan.FFmpeg'
    exit 1
}
if (-not (Test-Path -LiteralPath $Frames -PathType Container)) {
    Write-Error "Нет папки с кадрами: $Frames"
    exit 1
}
$Frames = (Resolve-Path -LiteralPath $Frames).Path
$first = Join-Path $Frames '0001.png'
if (-not (Test-Path -LiteralPath $first)) {
    Write-Error "В папке нет кадров 0001.png, 0002.png, …: $Frames"
    exit 1
}
$count = @(Get-ChildItem -LiteralPath $Frames -Filter '????.png').Count

$outDir = Split-Path -Parent ([System.IO.Path]::GetFullPath($Out))
if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
$Out = Join-Path (Resolve-Path -LiteralPath $outDir).Path (Split-Path -Leaf $Out)

$pattern = Join-Path $Frames '%04d.png'
$palette = Join-Path ([System.IO.Path]::GetTempPath()) ('gifpal-' + [guid]::NewGuid().ToString('N') + '.png')
$maxBytes = $MaxMB * 1MB

$curW = $Width
$curFps = $Fps
$attempt = 0
$size = 0

try {
    while ($true) {
        $attempt++
        $scale = "scale=${curW}:-1:flags=lanczos"
        $rate = "fps=$curFps"

        & ffmpeg -hide_banner -loglevel error -y -framerate $Fps -i $pattern `
            -vf "$rate,$scale,palettegen=stats_mode=diff" $palette
        if ($LASTEXITCODE -ne 0) { throw 'ffmpeg: не удалось собрать палитру' }

        & ffmpeg -hide_banner -loglevel error -y -framerate $Fps -i $pattern -i $palette `
            -lavfi "$rate,$scale [x]; [x][1:v] paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" `
            -loop $Loop $Out
        if ($LASTEXITCODE -ne 0) { throw 'ffmpeg: не удалось собрать гифку' }

        $size = (Get-Item -LiteralPath $Out).Length
        Write-Host ("Попытка {0}: ширина {1}, fps {2}, {3} КБ" -f $attempt, $curW, $curFps, [int][math]::Round($size / 1KB))

        if ($size -le $maxBytes) { break }
        if ($attempt -ge 4) {
            Write-Warning ("Не уложились в {0} МБ за 4 попытки." -f $MaxMB)
            break
        }
        $curW = [int][math]::Round($curW * 0.85)
        if ($attempt -ge 2 -and $curFps -gt 20) { $curFps = 20 }
    }
}
finally {
    if (Test-Path -LiteralPath $palette) { Remove-Item -LiteralPath $palette -Force }
}

# Итоговые размеры и число кадров — из самой гифки.
Add-Type -AssemblyName System.Drawing
$img = [System.Drawing.Image]::FromFile($Out)
try {
    $w = $img.Width
    $h = $img.Height
    $dim = New-Object System.Drawing.Imaging.FrameDimension($img.FrameDimensionsList[0])
    $k = $img.GetFrameCount($dim)
}
finally {
    $img.Dispose()
}

Write-Host ("OK: {0} ({1} КБ, {2}x{3}, кадров {4})" -f $Out, [int][math]::Round($size / 1KB), $w, $h, $k)
