# Рисует картинки канала из icons/sprites.json: значки к файлам и обложки постов без файла.
# Фон — как у гифок README: градиент #0A84FF → #8A5CF6 с розовым свечением #FF375F,
# на нём плитка #272727 и пиксельный значок (каждый пиксель — целый квадрат, без сглаживания).
#
#   powershell -ExecutionPolicy Bypass -File telegram\img.ps1
#
# Пишет telegram/img/thumb-<app>.jpg (320×320) и cover-<app>.png (1280×720).
# Windows PowerShell 5.1.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $here
$out = Join-Path $here 'img'
New-Item -ItemType Directory -Force -Path $out | Out-Null

$spr = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'icons\sprites.json') | ConvertFrom-Json
$cfg = Get-Content -Raw -Encoding UTF8 (Join-Path $here 'channel.json') | ConvertFrom-Json

function C([string]$hex, [int]$a = 255) {
    [System.Drawing.Color]::FromArgb($a, [Convert]::ToInt32($hex.Substring(1, 2), 16),
        [Convert]::ToInt32($hex.Substring(3, 2), 16), [Convert]::ToInt32($hex.Substring(5, 2), 16))
}

function RoundRect([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = 2 * $r
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    $p
}

# Фон: диагональный градиент и розовое свечение снизу справа
function Background($g, [int]$W, [int]$H) {
    $g.Clear((C '#0A84FF'))
    $rect = New-Object System.Drawing.Rectangle 0, 0, $W, $H
    # Кисть шире холста: иначе GDI+ оставляет светлую полосу по краю
    $big = New-Object System.Drawing.Rectangle -4, -4, ($W + 8), ($H + 8)
    $lin = New-Object System.Drawing.Drawing2D.LinearGradientBrush $big, (C '#0A84FF'), (C '#8A5CF6'), 35.0
    $g.FillRectangle($lin, $rect); $lin.Dispose()
    $R = [Math]::Max($W, $H) * 0.8
    $glow = New-Object System.Drawing.Drawing2D.GraphicsPath
    $glow.AddEllipse([float]($W * 0.97 - $R), [float]($H * 1.02 - $R), [float]($R * 2), [float]($R * 2))
    $pg = New-Object System.Drawing.Drawing2D.PathGradientBrush $glow
    $pg.CenterColor = C '#FF375F' 235
    $pg.FocusScales = New-Object System.Drawing.PointF 0.15, 0.15
    $pg.SurroundColors = @((C '#FF375F' 0))
    $g.FillPath($pg, $glow); $pg.Dispose(); $glow.Dispose()
}

# Плитка #272727 с мягкой тенью и тонкой кромкой
function Tile($g, [float]$x, [float]$y, [float]$s, [float]$r) {
    for ($i = 6; $i -ge 1; $i--) {
        $sh = RoundRect ($x - $i * 2) ($y - $i * 2 + $s * 0.03) ($s + $i * 4) ($s + $i * 4) ($r + $i * 2)
        $b = New-Object System.Drawing.SolidBrush (C '#000000' 10)
        $g.FillPath($b, $sh); $b.Dispose(); $sh.Dispose()
    }
    $p = RoundRect $x $y $s $s $r
    $b = New-Object System.Drawing.SolidBrush (C '#272727')
    $g.FillPath($b, $p); $b.Dispose()
    $pen = New-Object System.Drawing.Pen (C '#FFFFFF' 28), ([float][Math]::Max(1, $s / 200))
    $g.DrawPath($pen, $p); $pen.Dispose(); $p.Dispose()
}

# Значок: целые квадраты на целых координатах, сглаживание выключено
function Sprite($g, $rows, [float]$cx, [float]$cy, [float]$box) {
    $cols = $rows[0].Length; $n = $rows.Count
    $cell = [int][Math]::Floor($box / [Math]::Max($cols, $n))
    $ox = [int][Math]::Round($cx - $cell * $cols / 2); $oy = [int][Math]::Round($cy - $cell * $n / 2)
    $old = $g.SmoothingMode
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::None
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
    for ($y = 0; $y -lt $n; $y++) {
        for ($x = 0; $x -lt $cols; $x++) {
            $ch = [string]$rows[$y][$x]
            $hex = $spr.colors.$ch
            if (-not $hex) { continue }
            $b = New-Object System.Drawing.SolidBrush (C $hex)
            $g.FillRectangle($b, $ox + $x * $cell, $oy + $y * $cell, $cell, $cell); $b.Dispose()
        }
    }
    $g.SmoothingMode = $old
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Default
}

function NewCanvas([int]$W, [int]$H) {
    $bmp = New-Object System.Drawing.Bitmap $W, $H, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    Background $g $W $H
    @($bmp, $g)
}

function SaveJpeg($bmp, [string]$path, [long]$q) {
    $enc = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
    $ps = New-Object System.Drawing.Imaging.EncoderParameters 1
    $ps.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), $q
    $bmp.Save($path, $enc, $ps)
}

function Font([string]$name, [float]$size, $style) {
    try { New-Object System.Drawing.Font $name, $size, $style, ([System.Drawing.GraphicsUnit]::Pixel) }
    catch { New-Object System.Drawing.Font 'Segoe UI', $size, $style, ([System.Drawing.GraphicsUnit]::Pixel) }
}

foreach ($p in $cfg.apps.PSObject.Properties) {
    $app = $p.Name; $a = $p.Value
    $rows = $spr.sprites.$app
    if (-not $rows) { throw "Нет значка $app в icons/sprites.json" }

    # Значок к файлу: 320×320 JPEG
    $bmp, $g = NewCanvas 320 320
    Tile $g 44 44 232 56
    Sprite $g $rows 160 160 168
    $jpg = Join-Path $out "thumb-$app.jpg"
    SaveJpeg $bmp $jpg 90
    $g.Dispose(); $bmp.Dispose()
    if ((Get-Item $jpg).Length -gt 200KB) { throw "$jpg больше 200 КБ" }

    # Обложка для поста без файла: 1280×720
    $bmp, $g = NewCanvas 1280 720
    Tile $g 120 170 380 92
    Sprite $g $rows 310 360 252
    $white = New-Object System.Drawing.SolidBrush (C '#FFFFFF')
    $soft = New-Object System.Drawing.SolidBrush (C '#FFFFFF' 215)
    $f1 = Font 'Segoe UI Variable Display' 88 ([System.Drawing.FontStyle]::Bold)
    # Строка о приложении: шрифт уменьшается, пока текст не влезет в свою рамку
    $sz = 36
    do {
        $f2 = Font 'Segoe UI Variable Text' $sz ([System.Drawing.FontStyle]::Regular)
        $fit = $g.MeasureString($a.line, $f2, 620).Height -le 250
        if (-not $fit) { $f2.Dispose(); $sz -= 2 }
    } while (-not $fit -and $sz -gt 18)
    $f3 = Font 'Segoe UI Variable Text' 28 ([System.Drawing.FontStyle]::Regular)
    $g.DrawString($a.title, $f1, $white, 570, 196)
    $g.DrawString($a.line, $f2, $soft, (New-Object System.Drawing.RectangleF 576, 330, 620, 250))
    $g.DrawString('dev.txt™', $f3, $soft, 578, 600)
    $bmp.Save((Join-Path $out "cover-$app.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $f1.Dispose(); $f2.Dispose(); $f3.Dispose(); $white.Dispose(); $soft.Dispose()
    $g.Dispose(); $bmp.Dispose()
}

Get-ChildItem $out | ForEach-Object { '{0}  {1} КБ' -f $_.Name, [int][Math]::Ceiling($_.Length / 1KB) }
