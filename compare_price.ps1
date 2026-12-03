# Сравнение текущего каталога с прайсом поставщика.
# Вход: два CSV с разделителем ';' (utf-8 или cp1251), передаются аргументами командной строки
#   каталог: артикул;цена за штуку;остаток в штуках
#   прайс:   артикул;название;цена упаковки;штук в упаковке;остаток упаковок
# Выход: report.csv и price_errors.csv в папке скрипта.
# Запуск: powershell -ExecutionPolicy Bypass -File compare_price.ps1 <каталог.csv> <прайс.csv> [report.csv]

param(
    [Parameter(Mandatory=$true)][string]$CatalogPath,
    [Parameter(Mandatory=$true)][string]$PricePath,
    [string]$OutPath = ''
)

if (-not $OutPath) { $OutPath = Join-Path $PSScriptRoot 'report.csv' }

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName Microsoft.VisualBasic

# Корректное чтение CSV: кавычки и разделители внутри полей (TextFieldParser).
# Возвращает список записей — массивов полей; пустые строки пропускаются.
function Read-CsvRecords {
    param([string]$Path)
    $text = $null
    foreach ($enc in 'utf-8', 'cp1251') {
        try { $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::GetEncoding($enc)); break } catch {}
    }
    if ($null -eq $text) { throw "Не удалось прочитать $Path" }
    $records = New-Object System.Collections.Generic.List[string[]]
    $parser = New-Object Microsoft.VisualBasic.FileIO.TextFieldParser((New-Object System.IO.StringReader($text)))
    $parser.HasFieldsEnclosedInQuotes = $true
    $parser.SetDelimiters(';')
    try {
        while (-not $parser.EndOfData) {
            try { $fields = $parser.ReadFields() }
            catch [Microsoft.VisualBasic.FileIO.MalformedLineException] {
                throw "Некорректная строка CSV в ${Path}: $($parser.ErrorLine)"
            }
            if ($fields -and ($fields.Count -gt 1 -or $fields[0].Trim() -ne '')) { $records.Add($fields) }
        }
    } finally { $parser.Close() }
    return ,$records
}

function Normalize-Article {
    param([string]$s)
    return ($s -replace '[\s\u00a0]', '').ToUpper()
}

# возвращает $null для пустой строки, бросает исключение для не-числа
function To-Number {
    param([string]$s)
    $t = ($s -replace '\s', '').Replace(',', '.')
    if ($t -eq '') { return $null }
    $v = 0.0
    if (-not [double]::TryParse($t, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v)) {
        throw "не число: '$s'"
    }
    return $v
}

# целое неотрицательное число: пустая строка -> $null, дробное или отрицательное -> ошибка
function To-Count {
    param([string]$s, [string]$Field)
    $v = To-Number $s
    if ($null -ne $v -and ($v -lt 0 -or $v -ne [math]::Floor($v))) {
        throw "$Field должно быть целым неотрицательным числом, получено: '$s'"
    }
    return $v
}

# неотрицательная цена: пустая строка -> $null, отрицательная -> ошибка
function To-Price {
    param([string]$s, [string]$Field)
    $v = To-Number $s
    if ($null -ne $v -and $v -lt 0) { throw "$Field не может быть отрицательной: '$s'" }
    return $v
}

function Format-Num {
    param($v)
    if ($null -eq $v) { return '' }
    if ($v -eq [math]::Floor($v)) { return [int]$v }
    return [math]::Round($v, 2)
}

# ---------- каталог ----------
# Одинаковые строки (артикул+цена+остаток) учитываются один раз,
# конфликтующие строки артикула -> все строки на проверку, артикул исключается из сравнения.
$catalog = @{}          # артикул -> @{Price; Stock}
$catOk = @{}            # артикул -> список корректных строк
$catReview = New-Object System.Collections.Generic.HashSet[string]
$catErrors = New-Object System.Collections.Generic.List[object]
$i = 0
foreach ($c in (Read-CsvRecords $CatalogPath)) {
    $i++
    $line = ($c -join ';')
    if ($c.Count -lt 3) {
        $shortArt = if ($c.Count -ge 1) { Normalize-Article $c[0] } else { '' }
        if ($shortArt) { [void]$catReview.Add($shortArt) }
        $catErrors.Add([pscustomobject]@{Line=$i; File=$CatalogPath; Raw=$line; Reason='мало колонок — проверить'}); continue
    }
    $art = Normalize-Article $c[0]
    if (-not $art) { $catErrors.Add([pscustomobject]@{Line=$i; File=$CatalogPath; Raw=$line; Reason='пустой артикул'}); continue }
    try {
        $price = To-Price $c[1] 'цена'; $stock = To-Count $c[2] 'остаток'
    } catch { [void]$catReview.Add($art); $catErrors.Add([pscustomobject]@{Line=$i; File=$CatalogPath; Raw=$line; Reason=$_.Exception.Message}); continue }
    if ($null -eq $price) { [void]$catReview.Add($art); $catErrors.Add([pscustomobject]@{Line=$i; File=$CatalogPath; Raw=$line; Reason='пустая цена'}); continue }
    if ($null -eq $stock) { [void]$catReview.Add($art); $catErrors.Add([pscustomobject]@{Line=$i; File=$CatalogPath; Raw=$line; Reason='пустой остаток'}); continue }
    if (-not $catOk.ContainsKey($art)) { $catOk[$art] = New-Object System.Collections.Generic.List[object] }
    $catOk[$art].Add([pscustomobject]@{Price = $price; Stock = $stock; Line = $i; Raw = $line})
}
foreach ($art in $catOk.Keys) {
    $rows = $catOk[$art]
    $first = $rows[0]
    $same = $true
    foreach ($r in $rows) {
        if ($r.Price -ne $first.Price -or $r.Stock -ne $first.Stock) { $same = $false; break }
    }
    if ($same) { $catalog[$art] = @{Price = $first.Price; Stock = $first.Stock} }
    else {
        [void]$catReview.Add($art)
        foreach ($r in $rows) {
            $catErrors.Add([pscustomobject]@{Line=$r.Line; File=$CatalogPath; Raw=$r.Raw;
                Reason="конфликтующие данные артикула ${art} в каталоге: цена $(Format-Num $r.Price), остаток $(Format-Num $r.Stock) — исключён из автоматического сравнения"})
        }
    }
}

# ---------- прайс: разбор строк ----------
# okEntries: артикул -> список корректных строк; badArts: артикулы с некорректными строками
$okEntries = @{}
$badArts = New-Object System.Collections.Generic.HashSet[string]
$priceErrors = New-Object System.Collections.Generic.List[object]
$i = 0
foreach ($c in (Read-CsvRecords $PricePath)) {
    $i++
    $line = ($c -join ';')
    $art = if ($c.Count -ge 1) { Normalize-Article $c[0] } else { '' }
    if ($c.Count -lt 5) {
        if ($art) { [void]$badArts.Add($art) }
        $priceErrors.Add([pscustomobject]@{Line=$i; File=$PricePath; Raw=$line; Reason='мало колонок — проверить'})
        continue
    }
    $name = $c[1].Trim()
    if (-not $art) {
        $priceErrors.Add([pscustomobject]@{Line=$i; File=$PricePath; Raw=$line; Reason='пустой артикул'})
        continue
    }
    try {
        $packPrice = To-Price $c[2] 'цена упаковки'
        $packQty   = To-Count $c[3] 'штук в упаковке'
        $packs     = To-Count $c[4] 'остаток упаковок'
    } catch {
        if ($art) { [void]$badArts.Add($art) }
        $priceErrors.Add([pscustomobject]@{Line=$i; File=$PricePath; Raw=$line; Reason=$_.Exception.Message})
        continue
    }
    if ($null -eq $packPrice) {
        [void]$badArts.Add($art)
        $priceErrors.Add([pscustomobject]@{Line=$i; File=$PricePath; Raw=$line; Reason='пустая цена — проверить'})
        continue
    }
    if ($null -eq $packQty -or $packQty -le 0) {
        [void]$badArts.Add($art)
        $priceErrors.Add([pscustomobject]@{Line=$i; File=$PricePath; Raw=$line; Reason='нулевая/пустая упаковка — проверить'})
        continue
    }
    if ($null -eq $packs) {
        [void]$badArts.Add($art)
        $priceErrors.Add([pscustomobject]@{Line=$i; File=$PricePath; Raw=$line; Reason='пустой остаток упаковок — проверить'})
        continue
    }
    if (-not $okEntries.ContainsKey($art)) { $okEntries[$art] = New-Object System.Collections.Generic.List[object] }
    $okEntries[$art].Add([pscustomobject]@{
        Name = $name; PackPrice = $packPrice; PackQty = $packQty; Packs = $packs
        UnitPrice = $packPrice / $packQty; UnitStock = $packs * $packQty
        Src = "${PricePath}:строка $i"
        Raw = $line; Line = $i
    })
}

# ---------- прайс: дубликаты и конфликты ----------
# Одинаковые строки: артикул + название + цена упаковки + штук в упаковке + остаток упаковок.
# Конфликт внутри артикула -> все строки артикула идут на проверку, артикул исключается из сравнения.
$priceData = @{}    # артикул -> @{UnitPrice; UnitStock; Name; Src}
$reviewArts = New-Object System.Collections.Generic.HashSet[string]
foreach ($art in $okEntries.Keys) {
    $rows = $okEntries[$art]
    $first = $rows[0]
    $same = $true
    foreach ($r in $rows) {
        if ($r.Name -ne $first.Name -or $r.PackPrice -ne $first.PackPrice -or
            $r.PackQty -ne $first.PackQty -or $r.Packs -ne $first.Packs) { $same = $false; break }
    }
    if ($same) {
        $src = ($rows | ForEach-Object { $_.Src }) -join ' + '
        if ($rows.Count -gt 1) { $src += ' (дубликат)' }
        $priceData[$art] = @{UnitPrice = $first.UnitPrice; UnitStock = $first.UnitStock; Name = $first.Name; Src = $src}
    } else {
        [void]$reviewArts.Add($art)
        foreach ($r in $rows) {
            $priceErrors.Add([pscustomobject]@{Line=$r.Line; File=$PricePath; Raw=$r.Raw;
                Reason="конфликтующие данные артикула ${art}: название '$($r.Name)', цена уп. $(Format-Num $r.PackPrice), штук в уп. $($r.PackQty), упаковок $($r.Packs) — исключён из автоматического сравнения"})
        }
    }
}
foreach ($art in $badArts) { [void]$reviewArts.Add($art) }

# ---------- сравнение ----------
$report = New-Object System.Collections.Generic.List[object]
foreach ($art in ($catalog.Keys + $catReview + $reviewArts + $priceData.Keys | Sort-Object -Unique)) {
    $c = $catalog[$art]; $p = $priceData[$art]
    $status = ''; $detail = ''
    $catInfo = if ($c) { "в каталоге: цена $(Format-Num $c.Price), остаток $(Format-Num $c.Stock)" } else { '' }

    if ($catReview.Contains($art)) {
        $status = 'ТРЕБУЕТ ПРОВЕРКИ (каталог)'
        $detail = if ($catInfo) { $catInfo } else { 'нет достоверных данных каталога' }
    } elseif ($reviewArts.Contains($art)) {
        $status = 'ТРЕБУЕТ ПРОВЕРКИ (прайс)'
        $detail = if ($catInfo) { $catInfo } else { 'нет достоверных данных прайса' }
    } elseif ($c -and $p) {
        $chPrice = (Format-Num $c.Price) -ne (Format-Num $p.UnitPrice)
        $chStock = (Format-Num $c.Stock) -ne (Format-Num $p.UnitStock)
        if ($chPrice -and $chStock) {
            $status = 'ИЗМЕНЕНИЕ ЦЕНЫ И ОСТАТКА'
            $detail = "цена $(Format-Num $c.Price) -> $(Format-Num $p.UnitPrice); остаток $(Format-Num $c.Stock) -> $(Format-Num $p.UnitStock)"
        } elseif ($chPrice) {
            $status = 'ИЗМЕНЕНИЕ ЦЕНЫ'
            $detail = "цена $(Format-Num $c.Price) -> $(Format-Num $p.UnitPrice); остаток $(Format-Num $p.UnitStock)"
        } elseif ($chStock) {
            $status = 'ИЗМЕНЕНИЕ ОСТАТКА'
            $detail = "остаток $(Format-Num $c.Stock) -> $(Format-Num $p.UnitStock); цена $(Format-Num $p.UnitPrice)"
        } else {
            $status = 'БЕЗ ИЗМЕНЕНИЙ'
            $detail = "цена $(Format-Num $p.UnitPrice), остаток $(Format-Num $p.UnitStock)"
        }
    } elseif ($p) {
        $status = 'НОВАЯ ПОЗИЦИЯ'
        $detail = "цена $(Format-Num $p.UnitPrice), остаток $(Format-Num $p.UnitStock), название '$($p.Name)'"
    } else {
        $status = 'ТОЛЬКО В КАТАЛОГЕ (нет в прайсе)'
        $detail = $catInfo
    }
    if ($p -and $p.UnitStock -eq 0) { $status += ' [НЕДОСТУПЕН ДЛЯ ПУБЛИКАЦИИ: нулевой остаток]' }
    $report.Add([pscustomobject]@{
        'артикул' = $art
        'статус' = $status
        'детали' = $detail
        'исходники каталога' = if ($catReview.Contains($art)) { "${CatalogPath}: строки артикула $art — см. price_errors.csv" } elseif ($c) { "${CatalogPath}: артикул $art" } else { '' }
        'исходники прайса' = if ($p) { $p.Src } elseif ($reviewArts.Contains($art)) { "${PricePath}: строки артикула $art — см. price_errors.csv" } else { '' }
    })
}

$errPath = Join-Path $PSScriptRoot 'price_errors.csv'
$report | Export-Csv -Path $OutPath -NoTypeInformation -Encoding UTF8 -Delimiter ';'
$catErrors + $priceErrors | Export-Csv -Path $errPath -NoTypeInformation -Encoding UTF8 -Delimiter ';'

Write-Host "Отчёт: $OutPath ($($report.Count) позиций), ошибки/проверка: $errPath ($(($catErrors + $priceErrors).Count))"
$report | ForEach-Object { Write-Host "$($_.'артикул'): $($_.'статус') — $($_.'детали')" }
($catErrors + $priceErrors) | ForEach-Object { Write-Host "ОШИБКА: $($_.File):строка $($_.Line) '$($_.Raw)' — $($_.Reason)" }
