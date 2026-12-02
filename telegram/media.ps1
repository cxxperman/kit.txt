# Собирает ролики канала: telegram/media/<app>.mp4 — анимация над постом приложения.
# Кадр шириной 1080: 4:5 (1080×1350) или 1:1 (1080×1080) — смотря по пропорциям того, что показываем.
# Фон как у гифок README (#272727, градиент #0A84FF → #8A5CF6 под 20°, розовое свечение #FF375F).
# Сверху компактная шапка: плитка с пиксельным значком из icons/sprites.json, справа название и
# короткая строка. Всё остальное место — приложение в работе, обрезанное к месту действия и
# увеличенное (до ×2, lanczos), в скруглённой рамке с тенью. Цикл бесшовный: хвост ролика плавно
# переходит в его начало. MP4 H.264 yuv420p без звука.
#
#   powershell -ExecutionPolicy Bypass -File telegram\media.ps1            все приложения
#   powershell -ExecutionPolicy Bypass -File telegram\media.ps1 core aura  только эти
#
# Источник движения — кадры PNG сцены hero (--record), если они лежат на месте, иначе гифки из docs/
# приложения. Приложения скрипт не собирает и не запускает.
# Нужны Windows PowerShell 5.1 и ffmpeg в PATH. Репозитории приложений — рядом с kit.txt.
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Only)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $here
$dev = Split-Path -Parent $root
$out = Join-Path $here 'media'
$tmp = Join-Path ([IO.Path]::GetTempPath()) 'kit-telegram-media'
New-Item -ItemType Directory -Force -Path $out, $tmp | Out-Null
$inv = [Globalization.CultureInfo]::InvariantCulture

$spr = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'icons\sprites.json') | ConvertFrom-Json
$cfg = Get-Content -Raw -Encoding UTF8 (Join-Path $here 'channel.json') | ConvertFrom-Json

# Размеры и время
$W = 1080
$Fps = 25
$Len = 6.4      # длина ролика, с
$Fade = 0.5     # переход хвоста в начало, с
$MaxScale = 2.0 # больше не увеличиваем
$MaxBytes = 8MB

# Приложения. h — высота кадра: 1350 (4:5) или 1080 (1:1).
# clips — рамки сверху вниз. src — кандидаты по порядку: папка кадров 0001.png… или гифка.
# crop — x, y, ширина, высота места действия в кадре источника шириной ref (у гифки, уменьшенной из тех же
# кадров, пересчитывается). pre — сколько держать первый кадр, с; остаток до $Len добирается последним.
# zoom — наезд камеры (kapsula): ширина видимой области в пикселях ref — tight в покое, wide между
# кадрами from и to (переход — ramp кадров), по горизонтали центр cx; верх всегда у края.
$apps = [ordered]@{
    core    = @{ h = 1080; tag = 'Одно окно для всех приложений dev.txt™'
                 clips = @(@{ src = @("$dev\core.txt\docs\hero.gif"); ref = 720; crop = @(198, 35, 500, 400) }) }
    dock    = @{ h = 1350; tag = 'Док в духе macOS для Windows'
                 clips = @(@{ src = @("$dev\dock.txt\docs\hero.gif"); ref = 720; crop = @(22, 0, 680, 112) },
                           @{ src = @("$dev\dock.txt\docs\bin.gif");  ref = 720; crop = @(22, 0, 680, 210) },
                           @{ src = @("$dev\dock.txt\docs\menu.gif"); ref = 720; crop = @(22, 30, 680, 370) }) }
    smena   = @{ h = 1080; tag = 'Alt+Tab с живыми превью окон'; pre = 1.0
                 clips = @(@{ src = @("$dev\smena.txt\docs\hero.gif"); ref = 720; crop = @(10, 2, 700, 560) }) }
    metla   = @{ h = 1350; tag = 'Аккуратная уборка компьютера'
                 clips = @(@{ src = @("$dev\metla.txt\docs\hero.gif"); ref = 800; crop = @(255, 40, 515, 485) }) }
    kapsula = @{ h = 1080; tag = '«Остров» у верхнего края экрана'
                 clips = @(@{ src = @("$dev\kapsula.txt\docs\hero.gif"); ref = 720; crop = @(40, 0, 639, 358)
                              zoom = @{ cx = 320; tight = 500; wide = 624; from = 36; to = 108; ramp = 8 } }) }
    aura    = @{ h = 1080; tag = 'Обработка голоса в реальном времени'
                 clips = @(@{ src = @("$env:TEMP\aura-record\hero", "$dev\aura.txt\docs\hero.gif"); ref = 1068; crop = @(280, 55, 735, 590) }) }
    maska   = @{ h = 1080; tag = 'Ваш вид и ваши звонки для Discord'
                 clips = @(@{ src = @("$dev\maska.txt\dist\readme-gifs\hero", "$dev\maska.txt\docs\hero.gif"); ref = 1760; crop = @(42, 42, 1438, 998) }) }
    arkada  = @{ h = 1080; tag = 'Тема и плагин для клиента Steam'
                 clips = @(@{ src = @("$dev\arkada.txt\out\record\hero", "$dev\arkada.txt\docs\hero.gif"); ref = 1280; crop = @(285, 60, 950, 640) }) }
}

# Раскладка: шапка — полоса 240 px сверху, под ней рамки с полями 40 px.
# Если рамки по пропорциям не заполняют место целиком, остаток поровну уходит в поля над шапкой,
# между шапкой и рамками и под рамками.
$HeadH = 240; $HeadTop = 50; $Pad = 40
$TileSize = 140; $TileR = 34; $SpriteBox = 100
$GapClips = 24; $FrameR = 22

function N([double]$v) { $v.ToString('0.###', $inv) }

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

function Font([string]$name, [float]$size, $style) {
    try { New-Object System.Drawing.Font $name, $size, $style, ([System.Drawing.GraphicsUnit]::Pixel) }
    catch { New-Object System.Drawing.Font 'Segoe UI', $size, $style, ([System.Drawing.GraphicsUnit]::Pixel) }
}

# Фон как DemoLook в Recorder.cs: тёмная основа, сине-фиолетовый градиент под 20° и розовое свечение снизу справа
function Background($g) {
    $g.Clear((C '#272727'))
    $rect = New-Object System.Drawing.Rectangle 0, 0, $W, $H
    $big = New-Object System.Drawing.Rectangle -4, -4, ($W + 8), ($H + 8)
    $lin = New-Object System.Drawing.Drawing2D.LinearGradientBrush $big, (C '#0A84FF' 158), (C '#8A5CF6' 158), 20.0
    $g.FillRectangle($lin, $rect); $lin.Dispose()
    $rx = $W * 0.55; $ry = $H * 0.9; $cx = $W * 0.82; $cy = $H * 1.05
    $glow = New-Object System.Drawing.Drawing2D.GraphicsPath
    $glow.AddEllipse([float]($cx - $rx), [float]($cy - $ry), [float]($rx * 2), [float]($ry * 2))
    $pg = New-Object System.Drawing.Drawing2D.PathGradientBrush $glow
    $pg.CenterPoint = New-Object System.Drawing.PointF $cx, $cy
    $pg.CenterColor = C '#FF375F' 97
    $pg.SurroundColors = @((C '#FF375F' 0))
    $g.FillPath($pg, $glow); $pg.Dispose(); $glow.Dispose()
}

# Мягкая тень под прямоугольником со скруглением
function Shadow($g, [float]$x, [float]$y, [float]$w, [float]$h, [float]$r, [int]$layers, [float]$step, [float]$dy, [int]$alpha) {
    for ($i = $layers; $i -ge 1; $i--) {
        $sh = RoundRect ($x - $i * $step) ($y - $i * $step + $dy) ($w + $i * 2 * $step) ($h + $i * 2 * $step) ($r + $i * $step)
        $b = New-Object System.Drawing.SolidBrush (C '#000000' $alpha)
        $g.FillPath($b, $sh); $b.Dispose(); $sh.Dispose()
    }
}

# Значок: целые квадраты на целых координатах, без сглаживания
function Sprite($g, $rows, [float]$cx, [float]$cy, [float]$box) {
    $cols = $rows[0].Length; $n = $rows.Count
    $cell = [int][Math]::Floor($box / [Math]::Max($cols, $n))
    $ox = [int][Math]::Round($cx - $cell * $cols / 2); $oy = [int][Math]::Round($cy - $cell * $n / 2)
    $old = $g.SmoothingMode
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::None
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
    for ($y = 0; $y -lt $n; $y++) {
        for ($x = 0; $x -lt $cols; $x++) {
            $hex = $spr.colors.([string]$rows[$y][$x])
            if (-not $hex) { continue }
            $b = New-Object System.Drawing.SolidBrush (C $hex)
            $g.FillRectangle($b, $ox + $x * $cell, $oy + $y * $cell, $cell, $cell); $b.Dispose()
        }
    }
    $g.SmoothingMode = $old
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Default
}

function NewBitmap() {
    $bmp = New-Object System.Drawing.Bitmap $W, $H, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    @($bmp, $g)
}

function Probe([string]$path) {
    $s = (& ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0 $path) -split ','
    @([int]$s[0], [int]$s[1])
}

# Источник клипа: первый существующий кандидат
function Source($clip) {
    foreach ($s in $clip.src) {
        if (Test-Path -LiteralPath $s -PathType Container) {
            $frames = @(Get-ChildItem -LiteralPath $s -Filter '*.png' | Where-Object { $_.Name -match '^\d{4}\.png$' })
            if ($frames.Count -lt 2) { continue }
            $wh = Probe (Join-Path $s '0001.png')
            return @{ path = $s; gif = $false; w = $wh[0]; h = $wh[1]; frames = $frames.Count
                      input = @('-framerate', "$Fps", '-i', (Join-Path $s '%04d.png')) }
        }
        if (Test-Path -LiteralPath $s -PathType Leaf) {
            $wh = Probe $s
            $n = [int](& ffprobe -v error -count_frames -select_streams v:0 -show_entries stream=nb_read_frames -of csv=p=0 $s)
            return @{ path = $s; gif = $true; w = $wh[0]; h = $wh[1]; frames = $n; input = @('-i', $s) }
        }
    }
    throw "Нет источника: $($clip.src -join ' | ')"
}

$keys = if ($Only) { $Only } else { @($apps.Keys) }
foreach ($app in $keys) {
    $a = $apps[$app]
    if (-not $a) { throw "Нет приложения $app. Есть: $(@($apps.Keys) -join ', ')" }
    $H = [int]$a.h
    $title = $cfg.apps.$app.title
    $rows = $spr.sprites.$app
    if (-not $rows) { throw "Нет значка $app в icons/sprites.json" }
    $pre = if ($a.pre) { [double]$a.pre } else { 0.0 }

    # Клипы: источник и вырез в пикселях источника
    $clips = @()
    foreach ($c in $a.clips) {
        $s = Source $c
        $k = $s.w / [double]$c.ref
        $clips += @{ s = $s; k = $k; zoom = $c.zoom
                     cx = [int][Math]::Round($c.crop[0] * $k); cy = [int][Math]::Round($c.crop[1] * $k)
                     cw = [int][Math]::Floor($c.crop[2] * $k); ch = [int][Math]::Floor($c.crop[3] * $k) }
    }

    # Рамки: на всю ширину (1000), вместе — не выше места под шапкой; увеличение не больше $MaxScale
    $areaW = $W - 2 * $Pad
    $areaH = $H - $HeadH - $Pad - $GapClips * ($clips.Count - 1)
    $full = ($clips | ForEach-Object { $areaW * $_.ch / [double]$_.cw } | Measure-Object -Sum).Sum
    $fit = [Math]::Min(1.0, $areaH / $full)
    foreach ($c in $clips) {
        $scale = [Math]::Min($areaW * $fit / [double]$c.cw, $MaxScale)
        $c.fw = 2 * [int][Math]::Round($c.cw * $scale / 2)
        $c.fh = 2 * [int][Math]::Round($c.ch * $scale / 2)
        $c.x = [int](($W - $c.fw) / 2)
    }
    $stackH = ($clips | ForEach-Object { $_.fh } | Measure-Object -Sum).Sum + $GapClips * ($clips.Count - 1)
    $extra = [Math]::Max(0, ($H - $HeadH - $Pad) - $stackH) / 3
    $top = [int]($HeadTop + $extra)
    $y = [int]($HeadH + 2 * $extra)
    foreach ($c in $clips) { $c.y = $y; $y += $c.fh + $GapClips }

    # Фон с шапкой и тенями рамок
    $bmp, $g = NewBitmap
    Background $g
    $tx = $Pad
    Shadow $g $tx $top $TileSize $TileSize $TileR 6 2 6 10
    $p = RoundRect $tx $top $TileSize $TileSize $TileR
    $b = New-Object System.Drawing.SolidBrush (C '#272727'); $g.FillPath($b, $p); $b.Dispose()
    $pen = New-Object System.Drawing.Pen (C '#FFFFFF' 28), 1.5; $g.DrawPath($pen, $p); $pen.Dispose(); $p.Dispose()
    Sprite $g $rows ($tx + $TileSize / 2) ($top + $TileSize / 2) $SpriteBox

    # Справа от плитки: название (знак ™ маленький, на верхней линии) и короткая строка
    $white = New-Object System.Drawing.SolidBrush (C '#FFFFFF')
    $soft = New-Object System.Drawing.SolidBrush (C '#FFFFFF' 215)
    $typo = [System.Drawing.StringFormat]::GenericTypographic
    $fTitle = Font 'Segoe UI Variable Display' 76 ([System.Drawing.FontStyle]::Bold)
    $fTm = Font 'Segoe UI Variable Display' 30 ([System.Drawing.FontStyle]::Bold)
    $fTag = Font 'Segoe UI Variable Text' 34 ([System.Drawing.FontStyle]::Regular)
    $lx = $tx + $TileSize + 30
    $base = $title.TrimEnd([char]0x2122)
    $w1 = $g.MeasureString($base, $fTitle, 2000, $typo).Width
    $g.DrawString($base, $fTitle, $white, [float]$lx, [float]($top + 2), $typo)
    if ($base -ne $title) { $g.DrawString([string][char]0x2122, $fTm, $white, [float]($lx + $w1 + 4), [float]($top + 12), $typo) }
    $g.DrawString($a.tag, $fTag, $soft, [float]($lx + 2), [float]($top + 96), $typo)
    if ($lx + $g.MeasureString($a.tag, $fTag, 2000, $typo).Width -gt $W - $Pad) { throw "${app}: короткая строка не влезает в шапку" }
    foreach ($c in $clips) { Shadow $g $c.x $c.y $c.fw $c.fh $FrameR 12 3 12 8 }
    $bgPath = Join-Path $tmp "$app-bg.png"
    $bmp.Save($bgPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $white.Dispose(); $soft.Dispose(); $fTitle.Dispose(); $fTm.Dispose(); $fTag.Dispose(); $g.Dispose(); $bmp.Dispose()

    # Маска верхнего слоя: белое — фон поверх кадра, чёрное — окно рамки
    $bmp, $g = NewBitmap
    $g.Clear((C '#FFFFFF'))
    $b = New-Object System.Drawing.SolidBrush (C '#000000')
    foreach ($c in $clips) { $p = RoundRect $c.x $c.y $c.fw $c.fh $FrameR; $g.FillPath($b, $p); $p.Dispose() }
    $b.Dispose(); $g.Dispose()
    $maskPath = Join-Path $tmp "$app-mask.png"
    $bmp.Save($maskPath, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()

    # Тонкая светлая кромка рамки
    $bmp, $g = NewBitmap
    $g.Clear([System.Drawing.Color]::Transparent)
    $pen = New-Object System.Drawing.Pen (C '#FFFFFF' 36), 1.5
    foreach ($c in $clips) { $p = RoundRect ($c.x + 0.5) ($c.y + 0.5) ($c.fw - 1) ($c.fh - 1) $FrameR; $g.DrawPath($pen, $p); $p.Dispose() }
    $pen.Dispose(); $g.Dispose()
    $edgePath = Join-Path $tmp "$app-edge.png"
    $bmp.Save($edgePath, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()

    # ffmpeg: клипы с бесшовным циклом поверх фона, сверху фон с окнами и кромка
    $inputs = @('-loop', '1', '-framerate', "$Fps", '-i', $bgPath, '-loop', '1', '-framerate', "$Fps", '-i', $maskPath,
                '-loop', '1', '-framerate', "$Fps", '-i', $edgePath)
    $f = @('[0:v]format=rgba,split[bg][bg2]', '[1:v]format=gray[mask]', '[bg2][mask]alphamerge[top]')
    $last = '[bg]'
    for ($i = 0; $i -lt $clips.Count; $i++) {
        $c = $clips[$i]
        $inputs += $c.s.input
        $n = 3 + $i
        $dur = $c.s.frames / [double]$Fps
        $post = [Math]::Max(0, $Len + $Fade - $pre - $dur)
        $move = "crop=$($c.cw):$($c.ch):$($c.cx):$($c.cy),scale=$($c.fw):$($c.fh):flags=lanczos"
        if ($c.zoom) {
            # Наезд: вырез ×4 (lanczos), затем zoompan берёт окно нужной ширины и сводит его к размеру рамки
            $z = $c.zoom
            $zt = $c.cw / ($z.tight * $c.k); $zw = $c.cw / ($z.wide * $c.k)
            $ph = "(clip((on-$($z.from))/$($z.ramp),0,1)-clip((on-$($z.to))/$($z.ramp),0,1))"
            $zx = "$(N ($z.cx * $c.k * 4))-iw/zoom/2"
            $move = "crop=$($c.cw):$($c.ch):$($c.cx):$($c.cy),scale=$($c.cw * 4):$($c.ch * 4):flags=lanczos," +
                    "zoompan=z='$(N $zt)+($(N ($zw - $zt)))*$ph*$ph*(3-2*$ph)':x='$zx':y=0:d=1:s=$($c.fw)x$($c.fh):fps=$Fps"
        }
        $f += "[$($n):v]fps=$Fps,$move,format=gbrp," +
              "tpad=start_duration=$(N $pre):start_mode=clone:stop_duration=$(N $post):stop_mode=clone," +
              "trim=duration=$(N ($Len + $Fade)),setpts=PTS-STARTPTS,split[a$i][b$i]"
        $f += "[a$i]trim=start=$(N $Fade),setpts=PTS-STARTPTS[a2$i]"
        $f += "[b$i]trim=duration=$(N $Fade),setpts=PTS-STARTPTS[b2$i]"
        $f += "[a2$i][b2$i]xfade=transition=fade:duration=$(N $Fade):offset=$(N ($Len - $Fade)),format=rgba[c$i]"
        $f += "$last[c$i]overlay=x=$($c.x):y=$($c.y):eof_action=repeat[o$i]"
        $last = "[o$i]"
    }
    $f += "$last[top]overlay=0:0[t]"
    $f += '[t][2:v]overlay=0:0,format=yuv420p[v]'
    $graph = Join-Path $tmp "$app-graph.txt"
    [IO.File]::WriteAllText($graph, ($f -join ";`n"))

    $mp4 = Join-Path $out "$app.mp4"
    foreach ($crf in 17, 20, 23, 26) {
        & ffmpeg -v error -y @inputs -/filter_complex $graph -map '[v]' -t (N $Len) -r $Fps -an `
            -c:v libx264 -preset slow -crf $crf -profile:v high -pix_fmt yuv420p -movflags +faststart $mp4
        if ($LASTEXITCODE -ne 0) { throw "ffmpeg: ошибка на $app" }
        if ((Get-Item $mp4).Length -le $MaxBytes) { break }
    }
    $size = (Get-Item $mp4).Length
    if ($size -gt $MaxBytes) { throw "$mp4 больше 8 МБ" }
    $src = ($clips | ForEach-Object { '{0} ({1}×{2} → {3}×{4})' -f $_.s.path.Replace($dev + '\', ''), $_.cw, $_.ch, $_.fw, $_.fh }) -join ' + '
    '{0}: {1}×{2}, {3} с, {4} КБ, crf {5} ← {6}' -f $app, $W, $H, (N $Len), [int][Math]::Ceiling($size / 1KB), $crf, $src
}
