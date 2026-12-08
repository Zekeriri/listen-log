# 日语日记重译流程

> 本文档记录 2026-12-08 重译 2022 年 1 月全部 40 篇日记的完整做法，供后续批量重译复用。
>
> 环境：Windows + PowerShell 5.1（`pwsh` 未安装，注意这版不支持 `[System.Text.Json]` 与 `&&`）。
> 产物：`docs/a/*.html` 的中文正文与「复制整篇文章」数据被替换，日文原文与页面结构保持不变。
> 可直接复用的脚本在 [`tools/`](tools/)，操作顺序见第 12 节。

---

## 1. 背景与目标

`listen-log` 是 nyalra 的 note 日记静态站，文章日文原文与中文译文都放在 `docs/a/` 下的独立 HTML 里。

最初那批译文是**游客态**谷歌翻译产出的，语感偏硬、断句生硬。目标是：

- 用**已登录 Google 账号**的翻译结果重译（质量更好，长句更通顺）
- 只替换中文译文，**不动**日文原文、标题、上一篇/下一篇、CSS
- 保留原文的**段落结构**（空行、歌词逐行换行），不能把整篇压成一块
- 可断点续跑，长文（近 2 万字）也能处理

---

## 2. 页面结构（改动点定位）

每篇文章 `docs/a/nXXXXXXXXXXXX.html` 的关键片段：

```html
<header>
  <a class="back" href="../index.html">返回目录</a>
  <p class="date">2022-01-01 07:11</p>
  <h1>中文标题（机器翻译，保留不动）</h1>
  <p class="ja-title">日文标题（保留不动）</p>
</header>
<main>
  <article class="body">中文译文 ← 只替换这里</article>
  <p class="copy-end"><button type="button" data-copy>复制整篇文章</button></p>
  <div class="ja-source" hidden>日文原文 ← 保留不动</div>
  <textarea id="manual" readonly></textarea>
  <nav class="pager">上一篇 / 下一篇 ← 保留不动</nav>
</main>
<div class="toast" id="toast"></div>
<script id="zh-copy" type="application/json">"标题\n\n正文"</script>  ← 同步替换
<script> …复制按钮逻辑… </script>
```

两个必须同步改的字段：

| 位置 | 作用 | 格式 |
| --- | --- | --- |
| `article.body` | 页面显示 | HTML 转义后的纯文本，`style.css` 里 `.body { white-space: pre-wrap }`，换行即分段 |
| `script#zh-copy` | 「复制整篇文章」按钮的数据源 | JSON 字符串字面量，`"标题\n\n正文"` |

目录页 `docs/index.html` 里每条 `<li data-month="YYYY-MM">` 记录：

- `<span class="title">` 机翻中文标题
- `<span class="ja">` 日文标题
- `<a href="a/xxx.html" class="has-zh">` 表示已有译文（会在新标签页打开）

> 目录页**不需要改**：标题仍是原来的机翻标题，只有正文换了。

---

## 3. 方案总览

```text
┌────────────────┐   ①导出    ┌──────────────┐
│ docs/index.html│──────────▶│ ja-2022-01   │  (40 篇日文原文 + 标题 + 文件名)
│ docs/a/*.html  │  extract.ps1│   .json      │
└────────────────┘            └──────┬───────┘
                                     │ ②本地 HTTP 提供数据
                     ┌───────────────▼──────────────┐
                     │ localhost:8791  (/data /save) │
                     └───────────────▲──────────────┘
                                     │ ③fetch + 写回结果
        ┌────────────────────────────┴─────────────────────────────┐
        │  Cursor 内置浏览器标签页：translate.google.com（已登录）   │
        │  通过 CDP Runtime.evaluate 注入循环脚本                    │
        │  往输入框塞日文 → 读结果区 → 分段 → 重试 → 断点续跑         │
        └────────────────────────────┬─────────────────────────────┘
                                     │ ④POST 全量结果
                     ┌───────────────▼──────────────┐
                     │ zh-2022-01.json               │
                     └───────────────┬──────────────┘
                                     │ ⑤回写 + 校验
                     ┌───────────────▼──────────────┐
                     │ docs/a/*.html → git → 推送     │
                     └──────────────────────────────┘
```

为什么是这个方案，而不是更"直接"的做法：

| 想当然的做法 | 结果 | 实际选择 |
| --- | --- | --- |
| 直接 `fetch('translate.google.com/translate_a/single?...')` | **403**，`Error 403 (禁止访问)`，该类内部接口对 webview 已关闭 | 只能走页面 UI 的输入框 |
| 用官方 Cloud Translation API | 需要 GCP 项目 + 计费 key，且 `v2` 译文质量与"登录态网页版"不同 | 用户明确要登录态网页版结果 |
| 用剪贴板复制粘贴 | 40 篇 × 平均 1400 字，人工不可能；且剪贴板跨进程不稳定 | 脚本直接操作 DOM |
| 用 Playwright 之类的独立浏览器 | 拿不到用户已登录的 cookie，又要重新登录 | 直接用 Cursor 内置浏览器 + CDP |
| 一次性把全文塞进输入框 | 单篇最长 19,582 字，输入框与后端都撑不住，且会丢换行 | 按空行分段批处理 |

> CDP 限制：`Input.*` 系列方法被禁用（会串到 Cursor UI），只能用 `Runtime.evaluate`。
> 另有 `file://` 被导航工具拒绝，所以本地预览要另起一个 HTTP 服务。

---

## 4. 第一步：导出待译清单

从目录页取当月全部条目，再从每篇 HTML 里取日文原文。**注意**：有译文的文章，`article.body` 是中文，日文在 `div.ja-source`；没译文的文章，`article.body` 本身就是日文。两种情况都要兜住。

`extract.ps1`：

> 可运行版本在 `tools/extract.ps1`，月份与仓库路径都走参数。下面是最初的一次性版本，路径写死，保留原样以说明思路。

```powershell
$ErrorActionPreference = 'Stop'
$repo = 'C:\code\listen-log'
$outDir = 'C:\Users\24314\AppData\Local\Temp\listen-log-translate'
$idx = Get-Content (Join-Path $repo 'docs\index.html') -Raw -Encoding UTF8

# 按月抓 <li>，同时取出文件名、日期、双语标题
$items = [regex]::Matches($idx, '<li data-month="2022-01"[^>]*><a[^>]*href="a/(?<f>n[0-9a-f]+\.html)"[^>]*>.*?<span class="date">(?<d>[^<]+)</span><span class="title">(?<zt>[^<]*)</span><span class="ja">(?<jt>[^<]*)</span>')

$result = @()
foreach ($m in $items) {
    $file = $m.Groups['f'].Value
    $html = Get-Content (Join-Path $repo ('docs\a\' + $file)) -Raw -Encoding UTF8

    # 优先取隐藏的日文原文；没有则正文就是日文
    $jm = [regex]::Match($html, '<div class="ja-source" hidden>([\s\S]*?)</div>')
    $ja = if ($jm.Success) { $jm.Groups[1].Value }
          else { [regex]::Match($html, '<article class="body">([\s\S]*?)</article>').Groups[1].Value }

    # 去标签 + 反转义，保留换行
    $ja = $ja -replace '<br\s*/?>', "`n"
    $ja = $ja -replace '<[^>]+>', ''
    $ja = [System.Net.WebUtility]::HtmlDecode($ja).Trim()

    $result += [pscustomobject]@{
        file = $file; date = $m.Groups['d'].Value
        zhTitle = $m.Groups['zt'].Value; jaTitle = $m.Groups['jt'].Value
        ja = $ja; len = $ja.Length
    }
}

$result | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $outDir 'ja-2022-01.json') -Encoding UTF8
Write-Output ("count={0}" -f $result.Count)
Write-Output ("total chars={0}" -f (($result | Measure-Object -Property len -Sum).Sum))
Write-Output ("max len={0}" -f (($result | Measure-Object -Property len -Maximum).Maximum))
```

本次输出的体检结果：

```text
count=40   total chars=57372   max len=19582
最长：nfbb2e489d3ed.html（50 首歌词清单）19582 字
次长：nc6d7dea05b06.html（漫画 15 选）7412 字
其余 38 篇：508 ~ 1265 字
```

---

## 5. 第二步：本地中转服务

一个把结果**落盘**的小服务，同时解决三件事：给翻译页提供数据、接住翻译结果、避开 `file://` 限制。

`server.ps1`（监听 8791；可运行版本 `tools/server.ps1`，支持 `-Month`）：

```powershell
$ErrorActionPreference = 'Stop'
$dir = 'C:\Users\24314\AppData\Local\Temp\listen-log-translate'
$dataPath = Join-Path $dir 'ja-2022-01.json'
$savePath = Join-Path $dir 'zh-2022-01.json'

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add('http://localhost:8791/')
$listener.Start()
while ($listener.IsListening) {
    $ctx = $listener.GetContext(); $req = $ctx.Request; $res = $ctx.Response
    try {
        $res.Headers.Add('Access-Control-Allow-Origin', '*')
        $res.Headers.Add('Access-Control-Allow-Headers', 'content-type')
        $res.Headers.Add('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
        if ($req.HttpMethod -eq 'OPTIONS') { $res.StatusCode = 204 }
        elseif ($req.HttpMethod -eq 'GET' -and $req.Url.AbsolutePath -eq '/data') {
            $bytes = [IO.File]::ReadAllBytes($dataPath)
            $res.ContentType = 'application/json; charset=utf-8'
            $res.OutputStream.Write($bytes, 0, $bytes.Length)
        }
        elseif ($req.HttpMethod -eq 'POST' -and $req.Url.AbsolutePath -eq '/save') {
            $sr = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
            $body = $sr.ReadToEnd(); $sr.Close()
            [IO.File]::WriteAllText($savePath, $body, (New-Object Text.UTF8Encoding($false)))
            $b = [Text.Encoding]::UTF8.GetBytes('ok')
            $res.OutputStream.Write($b, 0, $b.Length)
        }
        else { $res.StatusCode = 404 }
    } catch { $res.StatusCode = 500 } finally { $res.Close() }
}
```

要点：

- 必须带 `Access-Control-Allow-Origin: *`，因为发起 `fetch` 的页面在 `translate.google.com` 域下（跨域）
- 用 `Start-Job` 或后台 Shell 启动，别占着主会话
- 另起一个 `serve-docs.ps1`（8792）静态托管 `docs/`，用于回写后肉眼验收
- 跑完记得 `Stop-Process`

---

## 6. 第三步：登录态页面 + CDP 注入

### 6.1 打开并确认登录

用浏览器工具打开 `https://translate.google.com/?sl=ja&tl=zh-CN&op=translate`，让用户手动登录，然后**用 DOM 校验**而不是靠肉眼看：

```js
// 返回 "signed-in: Google 账号：xxx" 才算登录成功
(() => {
  const a = document.querySelector('a[aria-label*="Google Account"], a[href*="myaccount.google.com"]');
  return a ? 'signed-in: ' + (a.getAttribute('aria-label') || a.href) : 'not signed in';
})()
```

### 6.2 页面上可用的 DOM 锚点

选择器都经过实测，谷歌前端类名会变，若失效先重新抓一遍：

| 用途 | 选择器 | 说明 |
| --- | --- | --- |
| 输入框 | `textarea` | 唯一一个可编辑 `textarea` |
| 结果文本 | `span.HwtZe` | `innerText` 含换行，直接可用 |
| 翻译中指示 | `.xsPT1b` | 出现即表示还在翻 |
| 错误提示 | `.y3G1Jb` | 出现「翻译时出错」；**注意它会一直残留** |

### 6.3 往输入框塞文本

React 受控组件，直接改 `value` 不触发：

```js
const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set;
const ta = document.querySelector('textarea');
setter.call(ta, text);
ta.dispatchEvent(new Event('input', { bubbles: true }));
```

### 6.4 分段策略（关键）

谷歌翻译会**吞掉空行**，甚至把短行合并成一段。所以不能简单按长度切。

分层切分：

1. **按空行切块**：`text.split(/\n[ \t]*\n/)` → 每个块内部的单换行（歌词逐行、引用）要原样保留
2. **块内按句号切**：单块超过 3000 字时，用 `split(/(?<=[。！？!?])/)` 按句切
3. **拼块**：把块用 `\n\n` 拼回去，总长逼近 3000 字就发一次请求

```js
function splitBlocks(text) {
  return text.replace(/\r/g, '').split(/\n[ \t]*\n/)
    .map(b => b.replace(/^[ \t]+/gm, '').trim())
    .filter(b => b.length > 0);
}

function groupBlocks(blocks, limit) {
  const out = []; let buf = [], size = 0;
  const flush = () => { if (buf.length) { out.push(buf.join('\n\n')); buf = []; size = 0; } };
  for (const b of blocks) {
    if (b.length > limit) {                 // 超长块：按句切
      flush();
      let s = '';
      for (const x of b.split(/(?<=[。！？!?])/)) {
        if (s.length + x.length > limit) { if (s.trim()) out.push(s); s = ''; }
        s += x;
      }
      if (s.trim()) out.push(s);
      continue;
    }
    if (size + b.length + 2 > limit) flush();
    buf.push(b); size += b.length + 2;
  }
  flush();
  return out;
}
```

### 6.5 完成判定（最容易出错的地方）

三个判据缺一不可：

```js
async function clearBox() {                     // 清空 → 结果区归零，作为"新请求"的起跑线
  for (let i = 0; i < 3; i++) {
    await setInput('');
    const s = Date.now();
    while (Date.now() - s < 8000) { if (!readResult()) return true; await sleep(300); }
  }
  return false;
}

async function translateOnce(text) {
  for (let attempt = 0; attempt < 6; attempt++) {
    await clearBox();
    await setInput(text);
    let last = '', stable = 0;
    const start = Date.now();
    while (Date.now() - start < 75000) {
      await sleep(500);
      const cur = readResult();                  // span.HwtZe 的 innerText
      if (cur) {
        if (cur === last) { stable++; if (stable >= 2) return cur; }  // 连续 2 次不变 = 译完
        else stable = 0;
      }
      last = cur;
    }
    await sleep(6000 + attempt * 5000);          // 指数退避后重来
  }
  throw new Error('translate failed: ' + text.slice(0, 30));
}
```

- **不要用 `.xsPT1b`（翻译中）消失作为完成信号**：它和结果渲染并不同步，容易读到半截
- **不要点击页面上的任何按钮**（尤其「重试」）：它是表单提交，会整页重载，注入的脚本上下文全丢
- **不要用 `.y3G1Jb`（错误提示）作为失败信号**：一旦出现过就永久留在 DOM 里，会让后续全部误判失败

### 6.6 行数校验 + 二分兜底

译文行数应与原文行数一致（`\n` 计数）。不一致就把这一块**对半拆**再翻，最多递归 3 层：

```js
async function translateBlock(text, depth = 0) {
  const want = text.split('\n').length;
  const out = await translateOnce(text);
  if (out.split('\n').length === want) return out;

  const blocks = splitBlocks(text);
  if (depth < 3 && blocks.length > 2) {         // 二分，而不是逐块重翻
    const mid = Math.ceil(blocks.length / 2);
    const a = await translateBlock(blocks.slice(0, mid).join('\n\n'), depth + 1);
    await sleep(700);
    const b = await translateBlock(blocks.slice(mid).join('\n\n'), depth + 1);
    return a + '\n\n' + b;
  }
  return out;
}
```

> 一开始写的是"逐块重翻"，19,582 字那篇有 446 个块，等于把请求数放大 400 倍，跑了 5 分钟只前进 0 篇。改成二分后同一篇只多花十几秒。

### 6.7 断点续跑

把已完成结果按文件名为 key 存 `localStorage`，每完成一篇就 `push` 到本地服务：

```js
window.__tr = {
  state: 'idle', total: 0, doneCount: 0, current: '', error: '', results: {},
  load() { try { this.results = JSON.parse(localStorage.getItem('tr5_results') || '{}'); } catch { this.results = {}; } },
  save() { try { localStorage.setItem('tr5_results', JSON.stringify(this.results)); } catch {} },
  async push(data) {
    const payload = JSON.stringify({ generated: new Date().toISOString(),
      items: data.map(d => ({ file: d.file, jaTitle: d.jaTitle, zhTitle: d.zhTitle, ja: d.ja, zh: this.results[d.file] || '' })) });
    await fetch('http://localhost:8791/save', { method: 'POST', headers: { 'content-type': 'application/json' }, body: payload });
  },
  async start() {
    this.state = 'running'; this.load();
    const data = await (await fetch('http://localhost:8791/data')).json();
    this.total = data.length;
    for (const item of data) {
      if (this.results[item.file]) { this.doneCount++; continue; }   // 跳过已完成
      this.current = item.file;
      const outs = [];
      for (const c of groupBlocks(splitBlocks(item.ja), 3000)) {
        outs.push(await translateBlock(c, 0));
        await sleep(900);                                            // 节流，别把翻译页打崩
      }
      this.results[item.file] = outs.join('\n\n');
      this.doneCount++;
      this.save();                                                   // 先存本地
      await this.push(data);                                         // 再落盘
      await sleep(900);
    }
    this.state = 'done';
  },
};
window.__tr.start();
```

### 6.8 轮询进度

脚本是 `async` 的，注入的 `evaluate` 会立刻返回，用独立的短查询看进度：

```js
JSON.stringify({ state: __tr.state, done: __tr.doneCount, total: __tr.total, current: __tr.current, error: __tr.error })
```

外层用 `sleep 150~300s` 的 Shell 调用做间隔（别用 `Runtime.evaluate` 里长 `await`，容易撞上 CDP 超时）。

---

## 7. 第四步：回写 HTML

只替换两个字段，其余字节级不动。用 `[IO.File]::WriteAllText` + `UTF8Encoding($false)` 保证**无 BOM**、保留原有换行。

`apply.ps1`：

> 可运行版本在 `tools/apply.ps1`，`-Month` 指定批次，已做空译文跳过与幂等保护。

```powershell
$ErrorActionPreference = 'Stop'
$repo = 'C:\code\listen-log'
$dir  = 'C:\Users\24314\AppData\Local\Temp\listen-log-translate'
$data = Get-Content (Join-Path $dir 'zh-2022-01.json') -Raw -Encoding UTF8 | ConvertFrom-Json

# PowerShell 5.1 没有 System.Text.Json，手写 JSON 转义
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

$changed = 0
foreach ($it in $data.items) {
    $path = Join-Path $repo ('docs\a\' + $it.file)
    $html = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    $body = $it.zh.Trim()

    # 中文标题保持原样（机翻标题不重译），用于拼「复制整篇文章」的数据
    $zhTitle = [System.Net.WebUtility]::HtmlDecode(
        [regex]::Match($html, '<h1>(.*?)</h1>').Groups[1].Value)

    $bodyHtml = Esc $body
    $newHtml = [regex]::Replace($html, '(?s)<article class="body">[\s\S]*?</article>', {
        param($m) '<article class="body">' + $bodyHtml + '</article>' })

    $payload = '"' + (JsonEsc ([string]($zhTitle + "`n`n" + $body))) + '"'
    $newHtml = [regex]::Replace($newHtml, '(?s)<script id="zh-copy" type="application/json">[\s\S]*?</script>', {
        param($m) '<script id="zh-copy" type="application/json">' + $payload + '</script>' })

    if ($newHtml -ne $html) {
        [IO.File]::WriteAllText($path, $newHtml, (New-Object Text.UTF8Encoding($false)))
        $changed++
    }
}
Write-Output ("updated files = {0}" -f $changed)
```

注意点：

- **不要用 `ConvertTo-Json` 生成 `zh-copy` 内容**：它会加 BOM/转义差异，且对 `\"` 处理与浏览器期望不一致；手写转义更可控
- 转义顺序必须是 `&` → `<` → `>`，否则会二次转义
- 用 `[IO.File]` 而不是 `Set-Content`，避免 BOM 与换行被改写

---

## 8. 第五步：校验

回写后必做：

```powershell
# 1) 行数一致性：译文行数 vs 原文行数
$diffs = foreach ($it in $ja.items) {
    $zl = (($zh.items | Where-Object file -eq $it.file).zh -split "`n").Count
    [pscustomobject]@{ file = $it.file; ja = ($it.ja -split "`n").Count; zh = $zl; diff = $zl - ($it.ja -split "`n").Count }
}
$diffs | Where-Object { $_.diff -ne 0 } | Format-Table -AutoSize

# 2) 空译文
$zh.items | Where-Object { -not $_.zh } | Measure-Object
```

浏览器里再验一次 `#zh-copy` 能解析且与正文一致：

```js
(() => {
  const t = JSON.parse(document.getElementById('zh-copy').textContent);
  const b = document.querySelector('article.body').innerText.trim();
  return JSON.stringify({
    copyLen: t.length, bodyLen: b.length,
    titleOk: t.startsWith(document.querySelector('h1').innerText),
    endsOk: t.trim().endsWith(b.slice(-30)),      // 防截断
  });
})()
```

本次结果：

```text
items=40  empty=0
行数完全一致：33 篇
行数差 1~2 行的：7 篇（谷歌合并了邻近短段，肉眼可读，不阻塞）
长文 nfbb2e489d3ed.html：原文 446 个正文行 / 249 个空行，译文完整保留
```

---

## 9. 第六步：提交与发布

```powershell
git add -A docs/a
git commit -m "用登录态谷歌翻译重译2022年1月四十篇" -m "按原文分段重译正文，保留日文原文与页面结构；复制全文数据同步更新。"
git push origin main
```

推送到 `main` 后，`.github/workflows/pages.yml` 自动部署到 GitHub Pages。

`git` 会刷一堆 `LF will be replaced by CRLF` 警告，属正常（仓库 `core.autocrlf` 设置），不影响内容。

---

## 10. 踩坑清单

| 现象 | 根因 | 对策 |
| --- | --- | --- |
| `translate_a/single` 返回 403 | 内部接口对 webview/脚本调用已封 | 放弃接口，走页面 UI |
| PowerShell 报 `&& 不是有效语句分隔符` | 5.1 的语法 | 用 `;` 串联，或分两条命令 |
| `Unable to find type [System.Text.Json.JsonSerializer]` | 5.1 只有 .NET Framework | 手写 `JsonEsc` |
| 注入脚本执行几轮后 `window.__tr` 变 `undefined` | 页面被重载 | 见下一条：绝不点页面按钮 |
| 点了「重试」后整页刷新、进度全丢 | 该按钮是表单提交 | 只靠重新 `setInput` 触发，不点任何按钮 |
| 后续全部判失败 | `.y3G1Jb`（错误提示）残留 DOM | 不用它作判据；必要时 `navigate` 重载页面清态 |
| 译文丢空行，40 篇压成一块 | `split(/\n+/)` 把连续空行也吃掉 | 改为按 `\n[ \t]*\n` 切块，块内单换行保留 |
| 长文跑 5 分钟无进展 | 逐块兜底 = 请求数 ×400 | 二分拆分，最多递归 3 层 |
| 读到半截译文 | 用「翻译中」消失作完成信号 | 改用「结果连续 2 次不变」 |
| `file://` 打不开本地预览 | 导航工具禁止 | 另起 `localhost:8792` 静态服务 |
| 跨域 `fetch` 失败 | 页面在 google.com，数据在 localhost | 服务端加 CORS 头 |
| 结果只存在浏览器里，重载就没了 | 只放内存 | 每篇 `localStorage` + `POST /save` 双写 |

---

## 11. 本次运行数据

| 项 | 数值 |
| --- | --- |
| 处理篇数 | 40（2022 年 1 月全部） |
| 原文总字数 | 57,372 |
| 最长单篇 | 19,582 字 |
| 请求数（粗估） | 约 160 次（40 篇 × 1~2 块 + 7 篇二分兜底） |
| 有效耗时 | 约 25 分钟（含 3 次失败重跑） |
| 文件改动 | 40 files, +857 / −864 |
| 提交 | `a70a421` |

质量对照（`n7c20e58e622d.html`《绝对不要用症状去搜》）：

```text
旧（游客态，近乎直译）：
  有瑞典的医师们做的、揶揄网上医疗信息的歌，名字就叫「绝对不要用症状去搜」。
  多么简单、有力的信息。

新（登录态）：
  瑞典的医生们曾创作过一首讽刺网络医疗信息的歌曲，歌名就叫《千万别用症状去谷歌（Google）》。
  这传达出的信息既简单又充满力量。
```

---

## 12. 下次复用清单

脚本已固化在 `tools/`，月份通过参数传，中间产物落在仓库的 `.translate/`（已在 `.gitignore` 里）。

```powershell
# 1) 导出目标月份的日文原文清单
powershell -NoProfile -File tools\extract.ps1 -Month 2022-02

# 2) 起数据服务（后台，等待翻译页来取）
powershell -NoProfile -File tools\server.ps1 -Month 2022-02

# 3) 起本地预览（可选，验收用）
powershell -NoProfile -File tools\serve-docs.ps1
```

4. 浏览器打开 translate 页面，**让用户确认已登录**，用 6.1 的表达式校验
5. 把 `tools\translate-runner.js` 的内容整段作为 `Runtime.evaluate` 的 expression 执行，返回 `ready` 后执行 `window.__tr.start()`
   （注意改文件顶部的 `MONTH`，它与 `localStorage` 断点 key 绑定）
6. 每 2~5 分钟查一次进度；`state` 变 `error` 就修脚本重注入（`localStorage` 会续跑）
7. 跑完 `state === 'done'` → 回写 → 校验行数 → 浏览器抽查 2~3 篇：

```powershell
# 4) 回写
powershell -NoProfile -File tools\apply.ps1 -Month 2022-02

# 5) 校验：行数一致性与空译文
$ja = Get-Content .translate\ja-2022-02.json -Raw -Encoding UTF8 | ConvertFrom-Json
$zh = Get-Content .translate\zh-2022-02.json -Raw -Encoding UTF8 | ConvertFrom-Json
foreach ($it in $ja) {
    $z = ($zh.items | Where-Object file -eq $it.file).zh
    $jl = ($it.ja -split "`n").Count
    $zl = ($z -split "`n").Count
    if (-not $z -or $jl -ne $zl) { "{0}  ja={1} zh={2}" -f $it.file, $jl, $zl }
}
```

8. `git add -A docs/a` → `git commit` → `git push origin main` → `Stop-Process` 关掉两个后端

> `apply.ps1` 是**幂等**的：同样的结果重复跑输出 `updated files = 0`，不会反复改动文件。
> 已用 2022-01 的成果验证过：从 `tools/` 重跑 extract + apply 后 `git status` 只剩新增的文档与脚本。

| 文件 | 作用 |
| --- | --- |
| `tools/extract.ps1` | 导出某月清单 → `.translate/ja-<Month>.json` |
| `tools/server.ps1` | 中转服务：`/data` 供数据、`/save` 收结果 |
| `tools/translate-runner.js` | 注入翻译页的循环脚本（分段、重试、断点） |
| `tools/apply.ps1` | 回写 HTML 正文与 `#zh-copy` |
| `tools/serve-docs.ps1` | 本地预览 `docs/`（替代被禁的 `file://`） |


---

## 13. 已知限制

- **译文风格不可控**：谷歌会按语境补译（例如把 «ググるな» 译成「别用谷歌搜」，并加英文括注），无法指定术语表
- **段落合并**：短段相邻时谷歌仍会合并，行数校验只能发现、不能修正；要让行数 100% 对齐，只能逐块发请求（成本 ×N）
- **依赖前端类名**：`span.HwtZe` / `.xsPT1b` 等是谷歌内部类名，改版即失效，需要重新抓选择器
- **无并发**：单标签页串行，40 篇约 25 分钟；没有做多标签并行（容易触发风控）
- **对超长单篇不友好**：超过 2 万字的文章建议拆成多篇处理，或改用文档翻译
