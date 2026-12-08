# 本地中转服务：给 translate.google.com 页面提供待译数据，并接住翻译结果
#
#   powershell -NoProfile -File tools\server.ps1 -Month 2022-01
#
#   GET  /data  -> .translate\ja-<Month>.json
#   POST /save  -> 写入 .translate\zh-<Month>.json
param(
    [string]$Month = '2022-01',
    [int]$Port = 8791,
    [string]$Dir = (Join-Path (Split-Path $PSScriptRoot -Parent) '.translate')
)

$ErrorActionPreference = 'Stop'
$dataPath = Join-Path $Dir ('ja-' + $Month + '.json')
$savePath = Join-Path $Dir ('zh-' + $Month + '.json')

if (-not (Test-Path $dataPath)) {
    throw "missing $dataPath, run tools\extract.ps1 first"
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()
Write-Output ("listening on http://localhost:{0}/  month={1}" -f $Port, $Month)

while ($listener.IsListening) {
    $ctx = $listener.GetContext()
    $req = $ctx.Request
    $res = $ctx.Response
    try {
        # 触发 fetch 的页面在 translate.google.com 域下，必须放开跨域
        $res.Headers.Add('Access-Control-Allow-Origin', '*')
        $res.Headers.Add('Access-Control-Allow-Headers', 'content-type')
        $res.Headers.Add('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')

        if ($req.HttpMethod -eq 'OPTIONS') {
            $res.StatusCode = 204
        }
        elseif ($req.HttpMethod -eq 'GET' -and $req.Url.AbsolutePath -eq '/data') {
            $bytes = [IO.File]::ReadAllBytes($dataPath)
            $res.ContentType = 'application/json; charset=utf-8'
            $res.OutputStream.Write($bytes, 0, $bytes.Length)
        }
        elseif ($req.HttpMethod -eq 'POST' -and $req.Url.AbsolutePath -eq '/save') {
            $sr = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
            $body = $sr.ReadToEnd()
            $sr.Close()
            [IO.File]::WriteAllText($savePath, $body, (New-Object Text.UTF8Encoding($false)))
            Write-Output ("saved {0} bytes" -f $body.Length)
            $b = [Text.Encoding]::UTF8.GetBytes('ok')
            $res.OutputStream.Write($b, 0, $b.Length)
        }
        else {
            $res.StatusCode = 404
        }
    }
    catch {
        Write-Output ('ERR ' + $_.Exception.Message)
        $res.StatusCode = 500
    }
    finally {
        $res.Close()
    }
}
