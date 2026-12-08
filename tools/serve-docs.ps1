# 本地预览 docs/ 静态站（浏览器导航工具禁止 file://，所以起个 HTTP 服务）
#
#   powershell -NoProfile -File tools\serve-docs.ps1
#
# 然后打开 http://localhost:8792/
param(
    [int]$Port = 8792,
    [string]$Root = (Join-Path (Split-Path $PSScriptRoot -Parent) 'docs')
)

$ErrorActionPreference = 'Stop'
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()
Write-Output ("serving {0} on http://localhost:{1}/" -f $Root, $Port)

$types = @{
    '.html' = 'text/html; charset=utf-8'
    '.css'  = 'text/css; charset=utf-8'
    '.js'   = 'text/javascript; charset=utf-8'
    '.json' = 'application/json; charset=utf-8'
    '.png'  = 'image/png'
    '.jpg'  = 'image/jpeg'
    '.svg'  = 'image/svg+xml'
}

while ($listener.IsListening) {
    $ctx = $listener.GetContext()
    $res = $ctx.Response
    try {
        $rel = [Uri]::UnescapeDataString($ctx.Request.Url.AbsolutePath).TrimStart('/')
        if ([string]::IsNullOrWhiteSpace($rel)) { $rel = 'index.html' }
        # 防目录穿越
        $rel = $rel -replace '\.\.', ''
        $full = Join-Path $Root $rel

        if (Test-Path $full -PathType Leaf) {
            $ext = [IO.Path]::GetExtension($full).ToLower()
            $ct = $types[$ext]
            if (-not $ct) { $ct = 'application/octet-stream' }
            $res.ContentType = $ct
            $bytes = [IO.File]::ReadAllBytes($full)
            $res.OutputStream.Write($bytes, 0, $bytes.Length)
        }
        else {
            $res.StatusCode = 404
        }
    }
    catch {
        $res.StatusCode = 500
    }
    finally {
        $res.Close()
    }
}
