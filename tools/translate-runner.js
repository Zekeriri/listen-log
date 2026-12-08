// 注入到已登录的 translate.google.com 页面里执行的批量翻译脚本。
//
// 用法（CDP Runtime.evaluate，returnByValue: true）：
//   1) 把本文件内容整段作为 expression 执行，最后一行是 IIFE，返回 "ready"
//   2) 再执行 window.__tr.start() 启动；进度用 JSON.stringify 查 __tr 状态
//
// 依赖 tools\server.ps1 在 localhost:8791 提供 /data 与 /save。
// MONTH 用于决定从哪个文件读数据、写到哪个文件。
(() => {
  // 可在注入前用 window.__TR_MONTH__ / window.__TR_PORT__ 覆盖，方便临时换批次或换端口
  const MONTH = window.__TR_MONTH__ || '2022-01';
  const KEY = 'tr_results_' + MONTH;  // localStorage 断点
  const LIMIT = 3000;                 // 单次请求的字符上限
  const PORT = window.__TR_PORT__ || 8791;

  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const taEl = () => document.querySelector('textarea');
  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set;
  const readResult = () => {
    const el = document.querySelector('span.HwtZe');
    return el ? el.innerText.replace(/\r/g, '').trim() : '';
  };
  const countLines = (t) => t.split('\n').length;

  // 按空行切块；块内单换行（歌词逐行、引用）必须保留
  function splitBlocks(text) {
    return text.replace(/\r/g, '').split(/\n[ \t]*\n/)
      .map((b) => b.replace(/^[ \t]+/gm, '').trim())
      .filter((b) => b.length > 0);
  }

  // 拼块到接近 LIMIT；超长块按句切
  function groupBlocks(blocks, limit) {
    const out = [];
    let buf = [];
    let size = 0;
    const flush = () => { if (buf.length) { out.push(buf.join('\n\n')); buf = []; size = 0; } };
    for (const b of blocks) {
      if (b.length > limit) {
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
      buf.push(b);
      size += b.length + 2;
    }
    flush();
    return out;
  }

  async function setInput(text) {
    const e = taEl();
    if (!e) throw new Error('no textarea');
    e.focus();
    setter.call(e, text);
    e.dispatchEvent(new Event('input', { bubbles: true }));
  }

  // 清空输入会让结果区归零，作为"新请求"的起跑线
  async function clearBox() {
    for (let i = 0; i < 3; i++) {
      await setInput('');
      const s = Date.now();
      while (Date.now() - s < 8000) {
        if (!readResult()) return true;
        await sleep(300);
      }
    }
    return false;
  }

  // 完成判据：结果连续 2 次不变。
  // 不要用 .xsPT1b 消失判完成（与渲染不同步），
  // 不要用 .y3G1Jb 判失败（出现过就永久残留），
  // 不要点页面上的任何按钮（表单提交会整页重载）。
  async function translateOnce(text) {
    for (let attempt = 0; attempt < 6; attempt++) {
      await clearBox();
      await setInput(text);
      let last = '';
      let stable = 0;
      const start = Date.now();
      while (Date.now() - start < 75000) {
        await sleep(500);
        const cur = readResult();
        if (cur) {
          if (cur === last) { stable += 1; if (stable >= 2) return cur; }
          else stable = 0;
        }
        last = cur;
      }
      await sleep(6000 + attempt * 5000); // 退避后重试
    }
    throw new Error('translate failed: ' + text.slice(0, 30));
  }

  // 行数不一致就对半拆再翻，最多递归 3 层（不要逐块重翻，那是请求数 ×N）
  async function translateBlock(text, depth = 0) {
    const want = countLines(text);
    const out = await translateOnce(text);
    if (countLines(out) === want) return out;

    const blocks = splitBlocks(text);
    if (depth < 3 && blocks.length > 2) {
      const mid = Math.ceil(blocks.length / 2);
      const a = await translateBlock(blocks.slice(0, mid).join('\n\n'), depth + 1);
      await sleep(700);
      const b = await translateBlock(blocks.slice(mid).join('\n\n'), depth + 1);
      return a + '\n\n' + b;
    }
    return out;
  }

  window.__tr = {
    state: 'idle', total: 0, doneCount: 0, current: '', error: '', results: {},
    load() {
      try { this.results = JSON.parse(localStorage.getItem(KEY) || '{}'); }
      catch (e) { this.results = {}; }
    },
    save() {
      try { localStorage.setItem(KEY, JSON.stringify(this.results)); } catch (e) { }
    },
    async push(data) {
      const payload = JSON.stringify({
        generated: new Date().toISOString(),
        items: data.map((d) => ({
          file: d.file, jaTitle: d.jaTitle, zhTitle: d.zhTitle, ja: d.ja,
          zh: this.results[d.file] || '',
        })),
      });
      try {
        await fetch('http://localhost:' + PORT + '/save', {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: payload,
        });
      } catch (e) { }
    },
    async start() {
      try {
        this.state = 'running';
        this.load();
        const res = await fetch('http://localhost:' + PORT + '/data');
        const data = await res.json();
        this.total = data.length;
        for (const item of data) {
          if (this.results[item.file]) { this.doneCount += 1; continue; }
          this.current = item.file;
          const outs = [];
          for (const c of groupBlocks(splitBlocks(item.ja), LIMIT)) {
            outs.push(await translateBlock(c, 0));
            await sleep(900);
          }
          this.results[item.file] = outs.join('\n\n');
          this.doneCount += 1;
          this.save();
          await this.push(data);
          await sleep(900);
        }
        this.state = 'done';
      } catch (e) {
        this.error = String(e && e.message ? e.message : e);
        this.state = 'error';
        this.save();
      }
    },
  };

  return 'ready';
})();
