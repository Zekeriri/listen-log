# 把一篇「旧模板」文章升级为译文模板：
#   - 正文替换为中文译文
#   - 追加 copy-end 按钮与 ja-source（日文原文）
#   - 移除旧 .bar 固定底栏，改用 zh-copy 数据 + 新复制脚本
#
#   powershell -NoProfile -File tools\upgrade-article.ps1 -Month 2021-01-09 -File ne809e121c008.html
param(
    [string]$Month = '2021-01-09',
    [string]$File = '',
    [string]$Repo = (Split-Path $PSScriptRoot -Parent),
    [string]$Dir = (Join-Path (Split-Path $PSScriptRoot -Parent) '.translate')
)

$ErrorActionPreference = 'Stop'

$src = Join-Path $Dir ('zh-' + $Month + '.json')
if (-not (Test-Path $src)) { throw "missing $src" }
$data = Get-Content $src -Raw -Encoding UTF8 | ConvertFrom-Json

$items = @($data.items)
if ($File) { $items = $items | Where-Object { $_.file -eq $File } }
if (-not $items) { throw "no item matched" }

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

function Esc([string]$s) {
    $s = $s -replace '&', '&amp;'
    $s = $s -replace '<', '&lt;'
    $s = $s -replace '>', '&gt;'
    return $s
}

# 新模板的复制脚本，从一篇已升级的文章里取，保证全站一致
$refPath = Join-Path $Repo 'docs\a\n6308ffa9768a.html'
$ref = [IO.File]::ReadAllText($refPath, [Text.Encoding]::UTF8)
$tail = $ref.Substring($ref.LastIndexOf('<script>'))   # <script> ... </script></body></html>

$changed = 0
foreach ($it in $items) {
    $path = Join-Path $Repo ('docs\a\' + $it.file)
    $html = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    $body = $it.zh.Trim()
    $ja = $it.ja.Trim()

    # 已升级过（有 ja-source）就跳过，避免二次插入
    if ($html -match 'class="ja-source"') {
        Write-Output ("skip already upgraded: {0}" -f $it.file)
        continue
    }

    $zhTitle = [System.Net.WebUtility]::HtmlDecode(
        [regex]::Match($html, '<h1>(.*?)</h1>').Groups[1].Value)

    # 1) 正文
    $newHtml = [regex]::Replace($html, '(?s)<article class="body">[\s\S]*?</article>', {
            param($m) '<article class="body">' + (Esc $body) + '</article>'
        })

    # 2) 在正文后插入复制按钮与日文原文
    $insert = "  <p class=`"copy-end`"><button type=`"button`" data-copy>复制整篇文章</button></p>`r`n  <div class=`"ja-source`" hidden>" + (Esc $ja) + "</div>"
    $newHtml = [regex]::Replace($newHtml, '(?s)(</article>)', {
            param($m) ($m.Groups[1].Value + "`r`n" + $insert)
        })

    # 3) 去掉旧固定底栏
    $newHtml = [regex]::Replace($newHtml, '(?s)\s*<div class="bar">[\s\S]*?</div>\s*', "`r`n")

    # 4) 用 zh-copy 数据 + 新脚本替换旧复制逻辑
    $payload = '"' + (JsonEsc ([string]($zhTitle + "`n`n" + $body))) + '"'
    $zhScript = "<script id=`"zh-copy`" type=`"application/json`">" + $payload + "</script>"
    $head = '<div class="toast" id="toast"></div>'
    $idx = $newHtml.IndexOf($head)
    if ($idx -lt 0) { throw "toast anchor not found in $($it.file)" }
    $newHtml = $newHtml.Substring(0, $idx) + $head + "`r`n" + $zhScript + "`r`n" + $tail

    if ($newHtml -ne $html) {
        [IO.File]::WriteAllText($path, $newHtml, (New-Object Text.UTF8Encoding($false)))
        $changed++
        Write-Output ("upgraded: {0}" -f $it.file)
    }
}

Write-Output ("updated files = {0}" -f $changed)
