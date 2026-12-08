# 把翻译结果回写进 docs/a/*.html
#
#   powershell -NoProfile -File tools\apply.ps1 -Month 2022-01
#
# 只替换两处：<article class="body"> 正文、<script id="zh-copy"> 复制用数据
param(
    [string]$Month = '2022-01',
    [string]$Repo = (Split-Path $PSScriptRoot -Parent),
    [string]$Dir = (Join-Path (Split-Path $PSScriptRoot -Parent) '.translate')
)

$ErrorActionPreference = 'Stop'
$src = Join-Path $Dir ('zh-' + $Month + '.json')
if (-not (Test-Path $src)) {
    throw "missing $src, run the browser translation pass first"
}
$data = Get-Content $src -Raw -Encoding UTF8 | ConvertFrom-Json

# PowerShell 5.1 没有 System.Text.Json，手写 JSON 字符串转义
function JsonEsc([string]$s) {
    $sb = New-Object Text.StringBuilder
    foreach ($ch in $s.ToCharArray()) {
        switch ($ch) {
            '\' { [void]$sb.Append('\\') }
            '"' { [void]$sb.Append('\"') }
            "`b" { [void]$sb.Append('\b') }
            "`f" { [void]$sb.Append('\f') }
            "`n" { [void]$sb.Append('\n') }
            "`r" { [void]$sb.Append('\r') }
            "`t" { [void]$sb.Append('\t') }
            default {
                if ([int]$ch -lt 32) { [void]$sb.Append(('\u{0:x4}' -f [int]$ch)) }
                else { [void]$sb.Append($ch) }
            }
        }
    }
    return $sb.ToString()
}

# 转义顺序必须是 & -> < -> >
function Esc([string]$s) {
    $s = $s -replace '&', '&amp;'
    $s = $s -replace '<', '&lt;'
    $s = $s -replace '>', '&gt;'
    return $s
}

$changed = 0
$skipped = @()
foreach ($it in $data.items) {
    if (-not $it.zh) { $skipped += $it.file; continue }

    $path = Join-Path $Repo ('docs\a\' + $it.file)
    $html = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    $body = $it.zh.Trim()

    # 中文标题保持原样（机翻标题不重译），用于拼「复制整篇文章」的数据
    $zhTitle = [System.Net.WebUtility]::HtmlDecode(
        [regex]::Match($html, '<h1>(.*?)</h1>').Groups[1].Value)

    $bodyHtml = Esc $body
    $newHtml = [regex]::Replace($html, '(?s)<article class="body">[\s\S]*?</article>', {
            param($m)
            '<article class="body">' + $bodyHtml + '</article>'
        })

    $payload = '"' + (JsonEsc ([string]($zhTitle + "`n`n" + $body))) + '"'
    $newHtml = [regex]::Replace($newHtml, '(?s)<script id="zh-copy" type="application/json">[\s\S]*?</script>', {
            param($m)
            '<script id="zh-copy" type="application/json">' + $payload + '</script>'
        })

    if ($newHtml -ne $html) {
        [IO.File]::WriteAllText($path, $newHtml, (New-Object Text.UTF8Encoding($false)))
        $changed++
    }
}

Write-Output ("updated files = {0}" -f $changed)
if ($skipped.Count -gt 0) {
    Write-Output ("skipped (empty zh) = {0}: {1}" -f $skipped.Count, ($skipped -join ', '))
}
