// 面板按应用里的尺寸、文案和流程复刻。数据是编造的，和应用的 SWEEP_DEMO=1 用同一份。
(() => {
'use strict';
const $ = s => document.querySelector(s);

// ---------------------------------------------------------------- 页面文案
const EN = {
  'nav.install': 'Install', title: 'Know what to clear at a glance',
  lede: "A disk cleaner that lives in your Mac's menu bar. What's safe to clear is already ticked, and it tells you what will just grow back.",
  download: 'Download for macOS', try: "The panel is live, so click around. Its data is made up, and the app's interface is in Chinese for now.",
  'groups.title': 'Grouped by how to treat it, not by technology',
  g1: 'Safe to clear', 'g1.d': 'Caches from package managers, compilers and browsers. They rebuild themselves, so they come ticked.',
  g2: 'Gone for good', 'g2.d': "The Trash, downloaded installers, virtual machines. You can't get the contents back, so you pick one by one.",
  g3: 'Grows back', 'g3.d': 'Caches you have cleared three or more times. Sweep tells you roughly how many days they take to return.',
  g4: 'Up to you', 'g4.d': 'WeChat files, papers, apps. This is your data, so Sweep only shows the size and opens it in Finder.',
  'speed.title': 'About a million files, scanned in seconds',
  b1: 'Before, running du', b2: 'Now, full scan', b3: 'Now, nothing changed',
  'speed.note': 'Measured on an Apple silicon Mac with 6 performance cores. Repeated full scans took 3.3 to 4.7 seconds. Idle, it uses no CPU and about 16 MB of memory.',
  'safe.title': "What it won't do",
  s1: 'Delete anywhere that isn’t registered. Documents, Desktop, Mail and Keychains are refused, subfolders included.',
  s2: 'Follow symlinks, so it never reaches into your NAS.',
  s3: 'Delete on a schedule. The only daily job is a scan.',
  s4: 'Decrypt WeChat databases. What it clears goes to quarantine first, and you can put it back.',
  s5: 'Give the AI a way to delete, or send it project names, file names or paths.',
  'install.title': 'Install', i1: 'Download the DMG', 'i1.d': ', open it, and drag Sweep into Applications.',
  i2: 'The app isn’t notarized by Apple. Before the first launch, run this once:',
  i3: 'To see WeChat and the Trash, turn Sweep on under Full Disk Access.',
  copy: 'Copy', f1: 'Releases', f2: 'Issues',
};
const nodes = [...document.querySelectorAll('[data-i18n]')];
const ZH = Object.fromEntries(nodes.map(n => [n.dataset.i18n, n.textContent]));
let lang = 'zh';
try { lang = localStorage.getItem('sweep-lang') || (/^zh/i.test(navigator.language) ? 'zh' : 'en'); } catch { /* 隐私模式 */ }
function applyLang() {
  const dict = lang === 'en' ? EN : ZH;
  nodes.forEach(n => { n.textContent = dict[n.dataset.i18n]; });
  document.documentElement.lang = lang === 'en' ? 'en' : 'zh-CN';
  $('#lang').textContent = lang === 'en' ? '中文' : 'English';
  $('#lang').lang = lang === 'en' ? 'zh-CN' : 'en';
  tick();
}
$('#lang').onclick = () => {
  lang = lang === 'en' ? 'zh' : 'en';
  try { localStorage.setItem('sweep-lang', lang); } catch { /* 隐私模式 */ }
  applyLang();
};
function tick() {
  $('#clock').textContent = new Date().toLocaleString(lang === 'en' ? 'en-US' : 'zh-CN',
    { month: 'short', day: 'numeric', weekday: 'short', hour: 'numeric', minute: '2-digit' });
}
setInterval(tick, 15000);

// ---------------------------------------------------------------- 演示数据（GB）
const TOTAL = 494.4;
const START = () => ({
  free: 71.4, page: 'clean', settings: false, action: 'idle', progress: 0, freed: 0, login: true,
  open: new Set(), kinds: false, purge: false, quarantine: 1.9, wxMoved: false, wxMessage: '', ai: false,
  groups: [
    ['easy', 'Rust 编译产物', '调试编译产物，下次编译重建', [['atlas-engine', 12.6], ['pixel-forge', 5.2], ['tiny-shell', 1.1]]],
    ['easy', 'Xcode 编译产物', '下次打开项目时重建索引', 8.7], ['easy', 'uv 缓存', 'Python 包，用到时重新下载', 6.4],
    ['easy', 'Homebrew 缓存', '旧版本和下载过的安装包', 3.1], ['easy', 'npm 缓存', '装依赖时重新下载', 2.8],
    ['easy', 'Chrome 缓存', '网页缓存，不含登录态', 1.6], ['easy', 'pip 缓存', '装依赖时重新下载', .4],
    ['once', '安卓模拟器', '模拟器和里面装过的东西', 9.3],
    ['once', '下载的安装包', '装完通常就没用了', [['design-assets.zip', 1.7], ['Figma-126.dmg', .9], ['node-v24.pkg', .3]]],
    ['once', '废纸篓', '清空后找不回来', 2.2],
    ['back', 'Gradle 缓存', '清过 4 次，大约 6 天就长回来', 5.6], ['back', 'Go 编译缓存', '清过 3 次，大约 4 天就长回来', 4.9],
    ['mine', '已安装的应用', '不用的应用可以自己卸载', 61.8], ['mine', '微信聊天文件', '聊天里的图片、视频和文件', 43.1],
    ['mine', 'Papers 文件夹', '论文与权重', 32.4],
    ['mine', 'Claude 虚拟机镜像', 'Cowork 虚拟机，下次用会重新下载。在受保护的位置，只能自己删', 11.2],
  ].map(([sec, title, note, size]) => {
    const multi = Array.isArray(size);
    return { sec, title, note, multi, items: (multi ? size : [[title, size]]).map(([name, gb]) => ({ name, gb, on: sec === 'easy' })) };
  }),
});
const SECTIONS = {
  easy: ['放心清', '都是缓存，用到时会自动重建'], once: ['删了就没了', '里面的内容找不回来，看一眼再删'],
  back: ['清了还会长回来', '急着腾空间时再清'], mine: ['自己决定', '是你的数据，Sweep 只显示不删'],
};
const KINDS = [['聊天文件', 18.6], ['聊天视频', 9.4], ['聊天图片', 5.8], ['聊天记录', 2.9], ['小程序和网页', 1.8], ['高清图副本', 1.5], ['图片缩略图', .8], ['缓存', .4]];
// 建议跟着剩下的项目走，清掉的不再提
const answer = () => {
  const left = title => sum(S.groups.find(g => g.title === title).items);
  const rust = left('Rust 编译产物'), xcode = left('Xcode 编译产物');
  return [
    rust && [`先清 Rust 编译产物，约 ${fmt(rust)}`, '下次编译会慢一些，代码不受影响。'],
    xcode && [`${rust ? '再' : '先'}清 Xcode 编译产物，约 ${fmt(xcode)}`, '重新打开项目时会重建索引。'],
    !rust && !xcode && ['大件缓存已经清掉了', '剩下的挑挑微信和不用的应用，省得最多。'],
    left('Gradle 缓存') && ['Gradle 缓存先别动', '它清过 4 次，大约 6 天就长回来。'],
  ].filter(Boolean);
};

let S = START();
let timer = 0;
const sum = list => list.reduce((s, x) => s + x.gb, 0);
const fmt = gb => gb >= 99.95 ? `${Math.round(gb)} GB` : gb >= .9995 ? `${gb.toFixed(1)} GB` : `${Math.round(gb * 1000)} MB`;
const all = () => S.groups.flatMap(g => g.items);
const picked = () => all().filter(i => i.on);

// ---------------------------------------------------------------- 视图
const svg = (d, extra = '') => `<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" ${extra}>${d}</svg>`;
const ICON = {
  scan: svg('<path d="M13 8a5 5 0 1 1-1.6-3.7M13 2.5v2.7h-2.7"/>'),
  gear: svg('<circle cx="8" cy="8" r="2.1"/><path d="M8 1.8v1.9M8 12.3v1.9M1.8 8h1.9M12.3 8h1.9M3.6 3.6 5 5M11 11l1.4 1.4M3.6 12.4 5 11M11 5l1.4-1.4"/>'),
  back: svg('<path d="M10 3 5 8l5 5"/>'), chev: svg('<path d="m6 3 5 5-5 5"/>'),
  on: svg('<circle cx="8" cy="8" r="7" fill="currentColor" stroke="none"/><path d="m5 8.2 2.1 2.1L11 6" stroke="#fff"/>', 'class="mark on"'),
  some: svg('<circle cx="8" cy="8" r="7" fill="currentColor" stroke="none"/><path d="M5 8h6" stroke="#fff"/>', 'class="mark on"'),
  off: svg('<circle cx="8" cy="8" r="6.3" stroke-width="1.2"/>', 'class="mark"'),
  folder: svg('<path d="M2 12V4.2c0-.6.4-1 1-1h3l1.3 1.5H13c.6 0 1 .4 1 1V12c0 .6-.4 1-1 1H3c-.6 0-1-.4-1-1ZM2 7h12" stroke-width="1.1"/>', 'class="mark"'),
  done: svg('<circle cx="8" cy="8" r="7" fill="#1e9e43" stroke="none"/><path d="m5 8.2 2.1 2.1L11 6" stroke="#fff"/>', 'class="mark"'),
  box: svg('<path d="m8 1.8 5.5 3v6.4L8 14.2l-5.5-3V4.8zM2.5 4.8 8 7.8l5.5-3M8 7.8v6.4"/>', 'style="color:#0a7cff"'),
  loop: svg('<path d="M3 7a5 5 0 0 1 9-2M13 9a5 5 0 0 1-9 2M12.4 2.4V5H9.8M3.6 13.6V11h2.6"/>', 'style="color:#d9730d"'),
};

function header() {
  const easy = sum(S.groups.filter(g => g.sec === 'easy').flatMap(g => g.items));
  const ratio = S.free / TOTAL;
  const line = ratio < .1 ? '快满了，该清了' : ratio < .2 ? (easy >= 1 ? '有点紧，可以清一清' : '有点紧，挑挑大件') : '空间够用';
  return `<div class="px"><div class="p-top"><h3>${line}</h3>
    <button type="button" class="icon-btn" data-do="reset" title="重来一遍" aria-label="重新扫描（演示里会恢复初始数据）">${ICON.scan}</button>
    <button type="button" class="icon-btn" data-do="settings" aria-label="设置">${ICON.gear}</button></div>
    <div class="bar"><i style="flex-grow:${TOTAL - S.free - easy}"></i>${easy ? `<i class="easy" style="flex-grow:${easy}"></i>` : ''}<i class="rest" style="flex-grow:${S.free}"></i></div>
    <div class="p-sub"><span>还剩 ${fmt(S.free)}，共 ${fmt(TOTAL)}</span>${easy ? `<i class="dot"></i>能清 ${fmt(easy)}` : ''}</div></div>
    <div class="tabs" role="tablist">${[['clean', '清理'], ['wechat', '微信'], ['advice', '建议 <small>3</small>']].map(([id, t]) =>
      `<button type="button" role="tab" aria-selected="${S.page === id}" data-do="page:${id}">${t}</button>`).join('')}</div>`;
}

function cleanPage() {
  const rows = Object.entries(SECTIONS).map(([id, [title, detail]]) => {
    const groups = S.groups.map((g, i) => [g, i]).filter(([g]) => g.sec === id && g.items.length);
    if (!groups.length) return '';
    return `<div class="sec"><p><b>${title}</b>${detail}</p><div class="card">${groups.map(([g, i]) => row(g, i)).join('')}</div></div>`;
  }).join('');
  return `<div class="scroll masked">${rows}</div><div class="action" aria-live="polite">${actionBar()}</div>`;
}

function row(g, i) {
  const n = g.items.filter(x => x.on).length;
  const mark = g.sec === 'mine' ? ICON.folder : n === 0 ? ICON.off : n === g.items.length ? ICON.on : ICON.some;
  const body = `${mark}<span class="txt">${g.title}<small>${g.multi ? `${g.items.length} 个 · ` : ''}${g.note}</small></span><span class="size">${fmt(sum(g.items))}</span>`;
  const main = g.sec === 'mine' ? `<div class="main">${body}</div>`
    : `<button type="button" class="main" role="checkbox" aria-checked="${n === 0 ? 'false' : n === g.items.length ? 'true' : 'mixed'}" data-do="group:${i}">${body}</button>`;
  const open = S.open.has(g.title);
  const chev = g.multi ? `<button type="button" class="chev" aria-expanded="${open}" aria-label="展开 ${g.title}" data-do="open:${i}">${ICON.chev}</button>` : '';
  const kids = g.multi && open ? g.items.map((x, k) =>
    `<div class="row child"><button type="button" class="main" role="checkbox" aria-checked="${x.on}" data-do="item:${i}:${k}">${x.on ? ICON.on : ICON.off}<span class="txt">${x.name}</span><span class="size">${fmt(x.gb)}</span></button></div>`).join('') : '';
  return `<div class="row">${main}${chev}</div>${kids}`;
}

function actionBar() {
  const list = picked(), size = fmt(sum(list));
  switch (S.action) {
    case 'confirm': return `<span class="txt"><b>永久删除 ${size}？</b><small>共 ${list.length} 项，不进废纸篓</small></span><button type="button" class="pbtn" data-do="cancel">取消</button><button type="button" class="pbtn red" data-do="confirm">删除</button>`;
    case 'running': return `<span class="txt" style="padding-right:8px">正在清理，${S.progress} / ${list.length}<div class="progress"><i style="width:${100 * S.progress / list.length}%"></i></div></span>`;
    case 'done': return `${ICON.done}<span class="txt"><b>已清掉 ${fmt(S.freed)}</b><small>现在还剩 ${fmt(S.free)}</small></span><button type="button" class="pbtn" data-do="cancel">好</button>`;
    default: return `<span class="txt"><b>${list.length ? size : '还没选'}</b><small>${list.length ? `已选 ${list.length} 项` : '勾上想清的再点清理'}</small></span><button type="button" class="pbtn go" data-do="ask" ${list.length ? '' : 'disabled'}>清理</button>`;
  }
}

function wechatPage() {
  const can = S.wxMoved ? 0 : 2.7;
  const legend = (c, t, n, gb) => `<div class="legend"><i class="dot" style="--c:${c}"></i><span class="txt">${t}<small class="fine">${n}</small></span><span class="num">${gb ? fmt(gb) : '0 MB'}</span></div>`;
  const quarantine = S.quarantine ? `<div class="card pad"><b>隔离区里还有 ${fmt(S.quarantine)}</b><p class="fine" style="margin:8px 0">微信用着没问题就彻底删掉，这时空间才真正腾出来。</p>
    <div class="foot-row">${S.purge ? `<span class="fine">删了找不回来</span><button type="button" class="pbtn" data-do="purge-no">取消</button><button type="button" class="pbtn red" data-do="purge-yes">彻底删除</button>`
      : `<span class="fine"></span><button type="button" class="pbtn" data-do="restore">还原</button><button type="button" class="pbtn" data-do="purge">彻底删除…</button>`}</div></div>` : '';
  return `<div class="scroll"><div class="card pad"><b>微信一共占 ${fmt(38.5 + can)}</b>
    <div class="split">${can ? `<i style="flex:${can};background:#0a7cff"></i>` : ''}<i style="flex:17;background:#d9730d"></i><i style="flex:21.5;background:#73757f"></i></div>
    ${legend('#0a7cff', '可以清', '原图还在的缩略图、缓存和临时文件', can)}${legend('#d9730d', '在微信里挑着删', '聊天图片、视频、朋友圈', 17)}${legend('#73757f', '不碰', '聊天记录和收到的文件', 21.5)}
    <hr><div class="foot-row"><span class="fine">先移到隔离区，<br>不合适可以还原</span><button type="button" class="pbtn go" data-do="move" ${can ? '' : 'disabled'}>移走 ${can ? fmt(can) : '0 MB'}</button></div>
    ${S.wxMessage ? `<p style="margin:12px 0 0;font-size:12px;font-weight:500" role="status">${S.wxMessage}</p>` : ''}</div>${quarantine}
    <div class="card pad"><button type="button" class="foot-row" aria-expanded="${S.kinds}" data-do="kinds"><b>都是些什么</b><span class="chev" style="margin:0" aria-hidden="true">${ICON.chev.replace('<svg', `<svg style="transform:rotate(${S.kinds ? 90 : 0}deg)"`)}</span></button>
    ${S.kinds ? KINDS.map(([k, gb]) => `<div class="kv"><span>${k}</span><span class="num">${fmt(gb)}</span></div>`).join('') : ''}</div></div>`;
}

function advicePage() {
  const ins = [[ICON.box, '微信聊天文件占了 43.1 GB', '这是清掉就真省下来的大头，值得花时间整理'],
    [ICON.loop, 'Gradle 缓存清过 4 次，大约 6 天就长回来', '累计清过 22.0 GB。急着腾空间时再清，平时不用管'],
    [ICON.loop, 'Go 编译缓存清过 3 次，大约 4 天就长回来', '累计清过 28.0 GB。急着腾空间时再清，平时不用管']];
  return `<div class="scroll"><div class="card" style="margin-bottom:14px">${ins.map(([i, t, d]) => `<div class="ins">${i}<span>${t}<small class="fine">${d}</small></span></div>`).join('')}</div>
    <div class="card pad"><div class="foot-row"><b style="flex:1">让 AI 看看</b><span class="fine">deepseek-chat</span></div>
    ${S.ai ? `<div class="ai">${answer().map(([t, d]) => `<b>${t}</b>\n${d}`).join('\n\n')}</div>` : '<p class="fine" style="margin:10px 0">它会自己查各项大小和清理记录，排出先清什么。只给建议，不会动文件；项目名和文件名也不会发出去。</p>'}
    <div class="foot-row"><span class="fine"></span><button type="button" class="pbtn go" data-do="ai">${S.ai ? '再问一次' : '给我建议'}</button></div></div></div>`;
}

function settingsPage() {
  return `<div class="px p-top" style="gap:6px"><button type="button" class="icon-btn" data-do="settings" aria-label="返回">${ICON.back}</button><h3 style="font-size:16px">设置</h3></div>
    <div class="scroll"><div class="card">
      <div class="row"><span class="txt">每天自动扫描<small>只看不删，顺手记下大小变化</small></span><span class="num">05:00</span></div>
      <div class="row"><span class="txt">开机时启动<small>待在菜单栏，平时不占 CPU</small></span><button type="button" class="switch" role="switch" aria-checked="${S.login}" aria-label="开机时启动" data-do="login"></button></div>
    </div></div>`;
}

const panel = $('#panel');
function render() {
  const before = panel.querySelector('.scroll');
  const key = S.settings ? 'settings' : S.page;
  const top = before && panel.dataset.key === key ? before.scrollTop : 0;
  const focus = document.activeElement?.dataset?.do;
  panel.innerHTML = S.settings ? settingsPage() : header() + { clean: cleanPage, wechat: wechatPage, advice: advicePage }[S.page]();
  panel.dataset.key = key;
  panel.querySelector('.scroll').scrollTop = top;
  // 重绘后把键盘焦点放回原来的按钮
  if (focus) panel.querySelector(`[data-do="${CSS.escape(focus)}"]`)?.focus({ preventScroll: true });
}

// ---------------------------------------------------------------- 操作
const DO = {
  page: id => { S.page = id; }, settings: () => { S.settings = !S.settings; }, login: () => { S.login = !S.login; },
  reset: () => { clearInterval(timer); const page = S.page; S = START(); S.page = page; },
  open: i => { const t = S.groups[i].title; S.open.has(t) ? S.open.delete(t) : S.open.add(t); },
  group: i => { if (S.action === 'running') return; const g = S.groups[i], on = !g.items.every(x => x.on); g.items.forEach(x => { x.on = on; }); S.action = 'idle'; },
  item: (i, k) => { if (S.action === 'running') return; const x = S.groups[i].items[k]; x.on = !x.on; S.action = 'idle'; },
  ask: () => { S.action = 'confirm'; }, cancel: () => { S.action = 'idle'; },
  confirm: () => {
    S.action = 'running'; S.progress = 0;
    const total = picked().length;
    timer = setInterval(() => {
      if (++S.progress >= total) {
        clearInterval(timer);
        S.freed = sum(picked()); S.free += S.freed; S.action = 'done';
        S.groups.forEach(g => { g.items = g.items.filter(x => !x.on); });
      }
      render();
    }, 220);
  },
  move: () => { S.wxMoved = true; S.quarantine += 2.7; S.wxMessage = '已把 2.7 GB（30198 个文件）移到隔离区'; },
  restore: () => { S.quarantine = 0; S.wxMoved = false; S.wxMessage = '已还原'; },
  purge: () => { S.purge = true; }, 'purge-no': () => { S.purge = false; },
  'purge-yes': () => { S.free += S.quarantine; S.wxMessage = `已腾出 ${fmt(S.quarantine)}`; S.quarantine = 0; S.purge = false; },
  kinds: () => { S.kinds = !S.kinds; }, ai: () => { S.ai = true; },
};
panel.addEventListener('click', e => {
  const b = e.target.closest('[data-do]');
  if (!b || b.disabled) return;
  const [name, ...args] = b.dataset.do.split(':');
  DO[name](...args);
  render();
  if (name === 'reset') { const s = panel.querySelector('[data-do=reset]'); s.classList.add('spin'); }
});
$('#broom').onclick = () => {
  const closed = panel.classList.toggle('closed');
  $('#broom').setAttribute('aria-expanded', String(!closed));
};

$('#copy').onclick = async () => {
  try { await navigator.clipboard.writeText($('#cmd').textContent); } catch { return; }
  $('#copy').textContent = lang === 'en' ? 'Copied' : '已复制';
  setTimeout(() => { $('#copy').textContent = lang === 'en' ? EN.copy : ZH.copy; }, 1500);
};

// 版本号跟着最新 release 走，取不到就用页面里写的
fetch('https://api.github.com/repos/winbeau/sweep/releases/latest').then(r => r.ok ? r.json() : null)
  .then(r => { if (r?.tag_name) $('#version').textContent = r.tag_name; }).catch(() => {});

applyLang();
render();
})();
