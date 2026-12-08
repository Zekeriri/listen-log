# 导出某个月份的待译清单（日文原文 + 双语标题 + 文件名）
#
#   powershell -NoProfile -File tools\extract.ps1 -Month 2022-01
#
# 产物：<Repo>\.translate\ja-<Month>.json
param(
    [string]$Month = '2022-01',
    [string]$Repo = (Split-Path $PSScriptRoot -Parent)
)

$ErrorActionPreference = 'Stop'
$outDir = Join-Path $Repo '.translate'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$idx = Get-Content (Join-Path $Repo 'docs\index.html') -Raw -Encoding UTF8

# 按月抓 <li>，同时取出文件名、日期、双语标题
$pattern = '<li data-month="' + [regex]::Escape($Month) + '"[^>]*><a[^>]*href="a/(?<f>n[0-9a-f]+\.html)"[^>]*>.*?<span class="date">(?<d>[^<]+)</span><span class="title">(?<zt>[^<]*)</span><span class="ja">(?<jt>[^<]*)</span>'
$items = [regex]::Matches($idx, $pattern)

if ($items.Count -eq 0) {
    throw "no entry found for month $Month"
}

$result = @()
foreach ($m in $items) {
    $file = $m.Groups['f'].Value
    $html = Get-Content (Join-Path $Repo ('docs\a\' + $file)) -Raw -Encoding UTF8

    # 有译文的文章日文在 div.ja-source；没译文的文章正文本身就是日文
    $jm = [regex]::Match($html, '<div class="ja-source" hidden>([\s\S]*?)</div>')
    if ($jm.Success) {
        $ja = $jm.Groups[1].Value
    } else {
        $ja = [regex]::Match($html, '<article class="body">([\s\S]*?)</article>').Groups[1].Value
    }

    # 去标签 + 反转义，保留换行
    $ja = $ja -replace '<br\s*/?>', "`n"
    $ja = $ja -replace '<[^>]+>', ''
    $ja = [System.Net.WebUtility]::HtmlDecode($ja).Trim()

    $result += [pscustomobject]@{
        file    = $file
        date    = $m.Groups['d'].Value
        zhTitle = $m.Groups['zt'].Value
        jaTitle = $m.Groups['jt'].Value
        ja      = $ja
        len     = $ja.Length
    }
}

$target = Join-Path $outDir ('ja-' + $Month + '.json')
$result | ConvertTo-Json -Depth 5 | Set-Content $target -Encoding UTF8

Write-Output ("month={0}" -f $Month)
Write-Output ("count={0}" -f $result.Count)
Write-Output ("total chars={0}" -f (($result | Measure-Object -Property len -Sum).Sum))
Write-Output ("max len={0}" -f (($result | Measure-Object -Property len -Maximum).Maximum))
Write-Output ("saved to {0}" -f $target)
