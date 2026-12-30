// 面板按应用里的尺寸、文案和流程复刻。数据是编造的，和应用的 SWEEP_DEMO=1 用同一份。
(() => {
'use strict';
const $ = s => document.querySelector(s);

// ---------------------------------------------------------------- 页面文案
const EN = {
  'nav.install': 'Install', title: 'Clear caches, installers and duplicates off your Mac',
  lede: 'Sweep is a menu bar app. Open it to see what is taking up space, tick what should go, and clean. Caches come ticked. Your own files don’t.',
  download: 'Download Sweep', need: '4.4 MB, needs macOS 14 or later',
  try: 'The panel works. Tick 下载的安装包 (downloaded installers), clean, and the files leave this window too. The data is made up. This panel shows the Chinese interface; the app also has an English one.',
  peek: 'Open in the panel',
  c1: 'What gets deleted, and what you can get back',
  t1: 'Caches from uv, npm, Homebrew and Chrome; Xcode, Rust and Swift build output', t1d: 'Ticked by default. Deleted outright and rebuilt the next time they’re needed. Projects being built are locked.',
  t5: 'node_modules, Python virtual environments, simulator and Android images', t5d: 'You tick them. Deleted outright; you download or install them again when you need them.',
  t2: 'Trash, installers, Android emulators', t2d: 'You tick them. They can’t be recovered, so installers are listed one by one.',
  t3: 'WeChat images, videos and files', t3d: 'You tick them. They wait in quarantine, and you can restore them for 30 days.',
  t4: 'Documents in Documents, Desktop and Downloads', t4d: 'You tick them. They move to the Trash.',
  'c1.p': 'Some caches are back within days. Once you’ve cleaned one three times, Sweep shows roughly how many days it takes to refill, so you can decide whether it’s worth the trouble.',
  c2: 'WeChat takes 43 GB, mostly old videos and files',
  'c2.p': 'Pick an age first, say older than six months, then images, videos or files. To check before deleting, open a type and pick files one at a time. The chat database is never touched.',
  'c2.q': 'WeChat has to quit for this. If it’s open, Sweep asks, quits it once you allow, and carries on.',
  c3: 'The same deck, saved three times',
  'c3.p': 'One copy in Documents and two in WeChat, one of them named “产品发布会(1)”. Sweep compares contents, so a renamed copy is still found. PDF, Word, PowerPoint and Excel all work this way.',
  'c3.q': 'Which copy stays follows a fixed order: your own folders, then Downloads, then WeChat.',
  c4: 'Settings',
  'c4.p': 'Sweep scans once a day at 5 a.m., or whenever you set it. Quarantine empties after 30 days; change that to 7, 90 or never.',
  'c4.q': 'The endpoint and key can stay empty. Fill them in and suggestions also take file names into account. Sweep asks before it sends any.',
  'speed.title': 'Time to scan about 1 million files',
  b1: 'Version 0.1, using du', b2: 'Now, full scan', b3: 'Now, nothing changed', replay: 'Play at real speed',
  'speed.note': 'Measured on an Apple silicon Mac with 6 performance cores; repeated full scans took 3.3 to 4.7 seconds. Idle, it uses no CPU and about 16 MB of memory.',
  'd.title': 'Move what doesn’t fit to an external drive',
  'd.p': 'Sweep finds large folders you rarely read or write, and says whether each can move and why. A link stays behind, so the old path still opens, and you can move things back at any time.',
  'd.q': 'Every file is read back from the drive and compared before the original is deleted. Moved folders open only while the drive is connected, and the drive holds the only copy, so back up what matters.',
  'install.title': 'Install', i1: 'Download the DMG', 'i1.d': ', open it, and drag Sweep into Applications. The app isn’t notarized by Apple, so run this in Terminal before the first launch:',
  i3: 'To clean WeChat and the Trash, also turn Sweep on in System Settings › Privacy & Security › Full Disk Access.',
  copy: 'Copy',
  'safe.title': 'Limits',
  s1: 'Caches are deleted only from registered locations. Sweep doesn’t follow symlinks or clean other disks. The daily job only scans. The one thing deleted automatically is expired quarantine, and you can turn that off.',
  s2: 'WeChat databases are not decrypted. If you connect a model and agree, it receives names, sizes, dates and a rough location such as “Downloads”. File contents and full paths are never sent.',
  f1: 'Releases', f2: 'Issues', f3: 'Free, MIT license',
};
const nodes = [...document.querySelectorAll('[data-i18n]')];
const ZH = Object.fromEntries(nodes.map(n => [n.dataset.i18n, n.textContent]));
let lang = 'zh';
try { lang = localStorage.getItem('sweep-lang') || (/^zh/i.test(navigator.language) ? 'zh' : 'en'); } catch { /* 隐私模式 */ }
function applyLang() {
  const dict = lang === 'en' ? EN : ZH;
  nodes.forEach(n => { n.textContent = dict[n.dataset.i18n]; });
  $('#drive-shot').src = `assets/drive-${lang}.webp`;
  $('#drive-shot').alt = lang === 'en' ? 'The Move to Drive page, with a suggestion and a reason for each folder' : '「搬到硬盘」页，逐个文件夹写着建议和原因';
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
const AGES = ['全部时间', '1 个月前', '3 个月前', '半年前', '1 年前'];
// [标识, 名称, 说明, 各年龄段大小（从近到远）]；缓存不分年龄段
const WECHAT_DATA = () => [
  ['缓存', [['cache', '缓存和临时文件', '', [.4]], ['thumb', '缩略图', '仅限原图还在的', [.8]], ['hd', '高清图副本', '保留普通清晰度的图片', [1.5]], ['web', '小程序和网页', '', [1.8]]]],
  ['聊天内容', [['image', '图片', '', [.5, .9, 1.1, 1.5, 1.8]], ['video', '视频', '', [.8, 1.4, 1.9, 2.2, 3.1]], ['file', '文件', '', [1.2, 2.3, 3.4, 4.6, 7.1]],
    ['forward', '转发记录中的附件', '', [.1, .2, .2, .3, .4]], ['moments', '朋友圈', '', [.2, .2, .2, .1, .1]]]],
];
let WECHAT = WECHAT_DATA();
let kinds = WECHAT.flatMap(([, list]) => list);
// [名称, 大小 MB, 位置, 建议, 理由, 重复组]；建议：del 删除、may 可以删除、keep 保留
const FILES = () => {
  const list = rows => ({ on: new Set(), filter: 'all', message: null, rows: rows.map(([name, mb, place, v, why, dup], id) => ({ id, name, mb, place, v, why, dup })) });
  const wx = list([['设计软件安装包.dmg', 1240, '微信 2025-11', 'del', '安装包，可重新下载'], ['活动照片合集.zip', 820, '微信 2025-08', 'may', '压缩包，确认已解压'],
    ['课程录屏讲义.pdf', 212, '微信 2024-10', 'may', '2 年前的文件'], ['产品发布会.pptx', 148, '微信 2026-05', 'keep', '共 2 份，保留这份', 1], ['产品发布会(1).pptx', 148, '微信 2026-05', 'del', '重复，保留微信中的', 1],
    ['季度预算表.xlsx', 18, '微信 2026-10', 'keep', '近 3 个月的文件'], ['展会报价单 v1.docx', 9, '微信 2026-02', 'may', '旧版本，较新的是 展会报价单 v2.docx'], ['房屋租赁合同.pdf', 3, '微信 2025-06', 'keep', '可能需要留存']]);
  const docs = list([['产品发布会.pptx', 148, '文稿/发布会', 'keep', '共 3 份，保留这份', 1], ['产品发布会.pptx', 148, '微信 2026-05', 'del', '重复，保留文稿中的', 1], ['产品发布会(1).pptx', 148, '微信 2026-05', 'del', '重复，保留文稿中的', 1],
    ['扩散模型综述.pdf', 38, 'Papers', 'keep', '共 3 份，保留这份', 2], ['扩散模型综述.pdf', 38, '下载', 'del', '重复，保留 Papers 中的', 2], ['扩散模型综述 (1).pdf', 38, '下载', 'del', '重复，保留 Papers 中的', 2],
    ['年度总结.docx', 13, '文稿', 'may', '1 年前的文件'], ['年度总结 初稿.docx', 12, '桌面', 'may', '旧版本，较新的是 年度总结.docx'], ['发票 2026-03.pdf', 1, '下载', 'keep', '可能需要留存']]);
  docs.filter = 'dup';
  return { wx, docs };
};
const FILTERS = { all: '全部文件', del: '建议删除', dup: '重复文件' };
const VERDICT = { del: '建议删除', may: '可以删除', keep: '建议保留' };
const START = () => ({
  free: 71.4, page: 'clean', settings: false, action: 'idle', progress: 0, freed: 0, login: true, open: new Set(), browse: null, lists: FILES(), model: 'deepseek-chat', share: true,
  wxRunning: true, quit: null, days: 30, saved: '2 个模型可用',
  wx: { on: new Set(['cache', 'thumb', 'hd']), gone: new Set(), age: 0, message: null, purging: false, quarantine: [{ gb: 1.9, kinds: [] }] },
  groups: [
    ['easy', 'Rust 编译产物', '', [['atlas-engine', 12.6], ['pixel-forge', 5.2], ['tiny-shell', 1.1]]],
    ['easy', 'Xcode 编译产物', '', 8.7], ['easy', 'uv 缓存', '', 6.4], ['easy', 'Homebrew 缓存', '', 3.1], ['easy', 'npm 缓存', '', 2.8],
    ['easy', 'Chrome 缓存', '不影响登录状态', 1.6], ['easy', 'pip 缓存', '', .4],
    ['once', 'Android 模拟器', '包含已安装的应用和数据', 9.3],
    ['once', '下载的安装包', '', [['design-assets.zip', 1.7], ['Figma-126.dmg', .9], ['node-v24.pkg', .3]]], ['once', '废纸篓', '', 2.2],
    ['back', 'Gradle 缓存', '已清理 4 次，约 6 天恢复原大小', 5.6], ['back', 'Go 编译缓存', '已清理 3 次，约 4 天恢复原大小', 4.9],
    ['mine', '应用程序', '', 61.8], ['mine', '微信', '', 43.2], ['mine', 'Papers 文件夹', '', 32.4], ['mine', 'Claude 虚拟机镜像', '需要在访达中手动删除', 11.2],
  ].map(([sec, title, note, size]) => {
    const multi = Array.isArray(size);
    return { sec, title, note, multi, items: (multi ? size : [[title, size]]).map(([name, gb]) => ({ name, gb, on: sec === 'easy' })) };
  }),
});
const SECTIONS = { easy: '缓存', once: '删除后无法恢复', back: '反复增长的缓存', mine: '其他占用' };

let S = START();
let timer = 0;
const sum = list => list.reduce((s, x) => s + x.gb, 0);
const fmt = gb => gb >= 99.95 ? `${Math.round(gb)} GB` : gb >= .9995 ? `${gb.toFixed(1)} GB` : `${Math.round(gb * 1000)} MB`;
const picked = () => S.groups.flatMap(g => g.items).filter(i => i.on);
const left = title => sum(S.groups.find(g => g.title === title).items);
const wxBytes = ([id, , , sizes]) => S.wx.gone.has(id) ? 0 : sizes.slice(sizes.length > 1 ? S.wx.age : 0).reduce((a, b) => a + b, 0);
const wxPicked = () => kinds.filter(([id]) => S.wx.on.has(id)).reduce((s, k) => s + wxBytes(k), 0);
const wxTotal = () => 2.9 + kinds.filter(([id]) => !S.wx.gone.has(id)).reduce((s, [, , , sizes]) => s + sizes.reduce((a, b) => a + b, 0), 0);

// ---------------------------------------------------------------- 视图
const svg = (d, extra = '') => `<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" ${extra}>${d}</svg>`;
const ICON = {
  scan: svg('<path d="M13 8a5 5 0 1 1-1.6-3.7M13 2.5v2.7h-2.7"/>'),
  gear: svg('<circle cx="8" cy="8" r="2.1"/><path d="M8 1.8v1.9M8 12.3v1.9M1.8 8h1.9M12.3 8h1.9M3.6 3.6 5 5M11 11l1.4 1.4M3.6 12.4 5 11M11 5l1.4-1.4"/>'),
  back: svg('<path d="M10 3 5 8l5 5"/>'), chev: svg('<path d="m6 3 5 5-5 5" stroke-width="2"/>'),
  on: svg('<rect x="1.5" y="1.5" width="13" height="13" rx="3.4" fill="currentColor" stroke="none"/><path d="m5 8.2 2.1 2.1L11 6" stroke="#fff"/>', 'class="mark on"'),
  some: svg('<rect x="1.5" y="1.5" width="13" height="13" rx="3.4" fill="currentColor" stroke="none"/><path d="M5 8h6" stroke="#fff"/>', 'class="mark on"'),
  off: svg('<rect x="2" y="2" width="12" height="12" rx="3" stroke-width="1.2"/>', 'class="mark"'),
  folder: svg('<path d="M2 12V4.2c0-.6.4-1 1-1h3l1.3 1.5H13c.6 0 1 .4 1 1V12c0 .6-.4 1-1 1H3c-.6 0-1-.4-1-1ZM2 7h12" stroke-width="1.1"/>', 'class="mark"'),
  lock: svg('<rect x="3.5" y="7" width="9" height="6.5" rx="1.6" fill="currentColor" stroke="none"/><path d="M5.5 7V5a2.5 2.5 0 0 1 5 0v2"/>', 'class="mark"'),
  done: svg('<circle cx="8" cy="8" r="7" fill="#1e9e43" stroke="none"/><path d="m5 8.2 2.1 2.1L11 6" stroke="#fff"/>', 'class="mark"'),
};
const button = (act, label, cls = '', attrs = '') => `<button type="button" class="${cls}" data-do="${act}" ${attrs}>${label}</button>`;

const topBar = () => `<div class="line"><div class="glass tabs" role="tablist">${[['clean', '清理'], ['wechat', '微信'], ['files', '文件']].map(([id, t]) =>
  button(`page:${id}`, t, '', `role="tab" aria-selected="${S.page === id}"`)).join('')}</div>${
  button('reset', ICON.scan, 'glass round', 'aria-label="重新扫描（演示中会恢复初始数据）" title="重新扫描"')}${button('settings', ICON.gear, 'glass round', 'aria-label="设置" title="设置"')}</div>`;

const overview = (value, label, legend, parts) => `<div class="over"><b>${value}</b><p><span>${label}</span>${legend ? `<i class="dot"></i>${legend}` : ''}</p>
  <div class="bar">${parts.map(([gb, cls]) => gb > .001 ? `<i class="${cls}" style="flex-grow:${gb * 1000}"></i>` : '').join('')}</div></div>`;
const module = (head, body) => `<div class="glass module">${head}<div class="scroll">${body}</div></div>`;
const action = (title, detail, buttons = '', icon = '') => `<div class="line" aria-live="polite"><div class="glass info">${icon}<span><b>${title}</b><small>${detail}</small></span></div>${buttons}</div>`;

const push = kind => kind === 'file' ? button('browse:wx', ICON.chev, 'chev', 'aria-label="查看文件"') : '';
const check = (act, state, title, note, gb, extra = '', child = '') => `<div class="row ${child}"><button type="button" class="main" role="checkbox" aria-checked="${state}" data-do="${act}">${
  state === 'true' ? ICON.on : state === 'mixed' ? ICON.some : ICON.off}<span>${title}${note ? `<small>${note}</small>` : ''}</span></button>${extra}<span class="size" data-do="${act}">${fmt(gb)}</span></div>`;
const fixed = (icon, title, note, gb) => `<div class="row"><div class="main">${icon}<span>${title}${note ? `<small>${note}</small>` : ''}</span></div><span class="size">${fmt(gb)}</span></div>`;

function groupRow(g, i) {
  if (g.sec === 'mine') return fixed(ICON.folder, g.title, g.note, sum(g.items));
  const n = g.items.filter(x => x.on).length, open = S.open.has(g.title);
  const state = n === 0 ? 'false' : n === g.items.length ? 'true' : 'mixed';
  const chev = g.multi ? button(`open:${i}`, ICON.chev, 'chev', `aria-expanded="${open}" aria-label="展开 ${g.title}"`) : '';
  return check(`group:${i}`, state, g.title, g.note, sum(g.items), chev)
    + (g.multi && open ? g.items.map((x, k) => check(`item:${i}:${k}`, String(x.on), x.name, '', x.gb, '', 'child')).join('') : '');
}

function cleanPage() {
  const easy = sum(S.groups.filter(g => g.sec === 'easy').flatMap(g => g.items));
  const body = Object.entries(SECTIONS).map(([id, title]) => {
    const rows = S.groups.map((g, i) => g.sec === id && g.items.length ? groupRow(g, i) : '').join('');
    return rows && `<section><h4>${title}</h4>${rows}</section>`;
  }).join('');
  const list = picked();
  const bars = {
    confirm: () => action(`删除 ${list.length} 个项目？`, '不会移到废纸篓', button('cancel', '取消', 'glass pill') + button('confirm', '删除', 'glass pill red')),
    running: () => action(`正在删除 ${S.progress}/${list.length}`, `<span class="progress"><i style="width:${100 * S.progress / list.length}%"></i></span>`),
    done: () => action(`已删除 ${fmt(S.freed)}`, `可用空间 ${fmt(S.free)}`, button('cancel', '完成', 'glass pill'), ICON.done),
    idle: () => list.length ? action(fmt(sum(list)), `已选 ${list.length} 项`, button('ask', '清理', 'glass pill go'))
      : action('未选择项目', '勾选后可清理', button('ask', '清理', 'glass pill', 'disabled')),
  };
  return module(overview(fmt(S.free), `可用，共 ${fmt(TOTAL)}`, easy ? `可清理 ${fmt(easy)}` : '', [[TOTAL - S.free - easy, 'used'], [easy, 'easy'], [S.free, '']]), body) + bars[S.action]();
}

// 微信开着时点了清理或还原，先问一声
const quitBar = () => action('需要退出微信', '退出后自动继续', button('noquit', '取消', 'glass pill') + button('quit', '允许', 'glass pill go'));
function wechatPage() {
  const w = S.wx, chosen = wxPicked(), total = wxTotal();
  const quarantine = w.quarantine.length ? `<section><h4>隔离区</h4><div class="row q"><span>${fmt(w.quarantine.reduce((t, q) => t + q.gb, 0))}<small>${w.purging ? '删除后无法还原' : S.days ? `满 ${S.days} 天自动删除` : '不会自动删除'}</small></span>${
    w.purging ? button('purge', '取消', 'mini') + button('drop', '删除', 'mini red') : button('restore', '还原', 'mini') + button('purge', '删除…', 'mini')}</div></section>` : '';
  const lists = WECHAT.map(([title, list]) => {
    const content = title === '聊天内容';
    const rows = list.filter(([id]) => !w.gone.has(id)).map(k => check(`kind:${k[0]}`, String(w.on.has(k[0])), k[1], k[2], wxBytes(k), push(k[0]))).join('');
    const age = content ? `<select aria-label="时间范围" data-age>${AGES.map((t, i) => `<option value="${i}" ${w.age === i ? 'selected' : ''}>${t}</option>`).join('')}</select>` : '';
    const note = content && list.some(([id]) => w.on.has(id)) ? '<p class="hint">清理后无法在聊天中打开，还原后恢复正常。</p>' : '';
    return rows && `<section><h4>${title}${age}</h4>${rows}${note}</section>`;
  }).join('');
  const bar = S.quit ? quitBar() : w.message ? action(...w.message, button('wxdone', '完成', 'glass pill'))
    : action(chosen ? fmt(chosen) : '未选择项目', chosen ? '移到隔离区，可还原' : '勾选后可清理', button('move', '清理', `glass pill ${chosen ? 'go' : ''}`, chosen ? '' : 'disabled'));
  return module(overview(fmt(total), '微信占用', chosen ? '已选' : '', [[chosen, 'easy'], [total - chosen, '']]),
    `${quarantine}${lists}<section>${fixed(ICON.lock, '聊天记录和账号数据', '', 2.9)}</section>`) + bar;
}

function filesPage(id) {
  const f = S.lists[id], rows = f.rows.filter(r => f.filter === 'all' || (f.filter === 'del' ? r.v === 'del' : r.dup));
  const gb = list => list.reduce((t, r) => t + r.mb, 0) / 1000;
  const del = f.rows.filter(r => r.v === 'del'), on = f.rows.filter(r => f.on.has(r.id)), dup = f.filter === 'dup';
  const seen = new Set();
  const body = rows.map(r => {
    const copy = dup && seen.has(r.dup); seen.add(r.dup);
    const tag = `<b class="${r.v}">${dup && r.v === 'keep' ? '保留' : VERDICT[r.v]}</b>`;
    return check(`file:${id}:${r.id}`, String(f.on.has(r.id)), r.name, `${tag}${dup ? r.place : r.why}`, r.mb / 1000, '', copy ? 'copy' : '');
  }).join('');
  const bar = `<div class="filter"><select aria-label="显示哪些文件" data-filter="${id}">${Object.entries(FILTERS).map(([k, t]) => `<option value="${k}" ${f.filter === k ? 'selected' : ''}>${t}</option>`).join('')}</select></div>`;
  const where = id === 'wx' ? '隔离区' : '废纸篓';
  const act = S.quit ? quitBar() : f.message ? action(...f.message, button(`filedone:${id}`, '完成', 'glass pill'))
    : on.length ? action(fmt(gb(on)), `${on.length} 个文件，移到${where}`, button(`filemove:${id}`, '清理', 'glass pill go'))
    : del.length && !f.offered ? action(`建议删除 ${del.length} 个文件`, `共 ${fmt(gb(del))}`, button(`pick:${id}`, '选中', 'glass pill'))
    : action('未选择文件', '勾选后可清理', button('x', '清理', 'glass pill', 'disabled'));
  return module(overview(fmt(gb(f.rows)), `${f.rows.length} 个文件`, del.length ? `建议删除 ${fmt(gb(del))}` : '', [[gb(del), 'easy'], [gb(f.rows) - gb(del), '']]) + bar,
    `<section>${body || '<p class="hint">没有文件</p>'}</section>`) + act;
}

const titleBar = (act, title) => `<div class="line">${button(act, ICON.back, 'glass round', 'aria-label="返回"')}<div class="glass tabs title">${title}</div></div>`;
const settingsPage = () => titleBar('settings', '设置')
  + module('', `<div class="set"><span>每天自动扫描<small>只扫描，不删除</small></span><span class="time">05:00</span></div><div class="set"><span>自动清空隔离区<small>${S.days ? `满 ${S.days} 天后永久删除` : '只能在微信页手动删除'}</small></span><select aria-label="自动清空隔离区" data-days>${[[7, '7 天'], [30, '30 天'], [90, '90 天'], [0, '从不']].map(([d, t]) => `<option value="${d}" ${S.days === d ? 'selected' : ''}>${t}</option>`).join('')}</select></div><div class="set"><span>登录时打开</span>${button('login', '', 'switch', `role="switch" aria-checked="${S.login}" aria-label="登录时打开"`)}</div>`)
  + module('', `<div class="set key"><span>接口地址</span><i>https://api.deepseek.com</i></div><div class="set key"><span>密钥</span><i>••••••••</i></div>
    <div class="set key"><span>模型</span><input aria-label="模型" data-model list="models" value="${S.model.replace(/[&"<]/g, c => `&#${c.charCodeAt()};`)}" spellcheck="false" autocomplete="off"><datalist id="models"><option>deepseek-chat<option>deepseek-reasoner</datalist></div>
    <div class="set note"><span><small>${S.saved}</small></span>${button('save', '保存', 'mini')}</div>
    <div class="set"><span>发送文件名<small>连同大小和日期，发送到 api.deepseek.com</small></span>${button('share', '', 'switch', `role="switch" aria-checked="${S.share}" aria-label="发送文件名"`)}</div>`);

const panel = $('#panel');
function render() {
  const key = S.settings ? 'settings' : S.browse ? `browse-${S.browse}` : S.page;
  const top = panel.dataset.key === key ? panel.querySelector('.scroll')?.scrollTop ?? 0 : 0;
  const focus = document.activeElement?.dataset?.do;
  panel.innerHTML = S.settings ? settingsPage() : S.browse ? titleBar('browse:', '文件') + filesPage(S.browse)
    : topBar() + { clean: cleanPage, wechat: wechatPage, files: () => filesPage('docs') }[S.page]();
  panel.dataset.key = key;
  panel.querySelector('.scroll').scrollTop = top;
  drawFinder();
  // 重绘后把键盘焦点放回原来的按钮
  if (focus) panel.querySelector(`button[data-do="${CSS.escape(focus)}"]`)?.focus({ preventScroll: true });
}

// ---------------------------------------------------------------- 「下载」窗口：里面的文件和面板是同一份数据
const page = ext => `<svg viewBox="0 0 48 58" aria-hidden="true"><path class="sheet" d="M5 1h26l12 12v41a3 3 0 0 1-3 3H5a3 3 0 0 1-3-3V4a3 3 0 0 1 3-3Z"/><path class="fold" d="M31 1v9a3 3 0 0 0 3 3h9"/><text x="22.5" y="44">${ext}</text></svg>`;
const folder = '<svg viewBox="0 0 64 58" aria-hidden="true"><path class="back" d="M4 12a4 4 0 0 1 4-4h15l6 6h27a4 4 0 0 1 4 4v30a4 4 0 0 1-4 4H8a4 4 0 0 1-4-4Z"/><path class="front" d="M4 21h56v27a4 4 0 0 1-4 4H8a4 4 0 0 1-4-4Z"/></svg>';
function drawFinder() {
  const box = $('#finder .icons');
  const files = [{ name: '旅行照片', dir: true },
    ...(S.groups.find(g => g.title === '下载的安装包')?.items ?? []),
    ...S.lists.docs.rows.filter(r => r.place === '下载').map(r => ({ name: r.name, on: S.lists.docs.on.has(r.id) })),
    { name: 'IMG_2041.heic' }];
  const old = new Map([...box.children].filter(n => !n.gone).map(n => [n.dataset.name, n]));
  files.forEach((f, i) => {
    let n = old.get(f.name);
    old.delete(f.name);
    if (!n) {
      n = document.createElement('div');
      n.dataset.name = f.name;
      n.innerHTML = (f.dir ? folder : page(f.name.split('.').pop())) + '<span></span>';
      n.lastChild.textContent = f.name;
      box.insertBefore(n, box.children[i] ?? null);
    }
    n.classList.toggle('picked', Boolean(f.on));
  });
  old.forEach(n => {
    n.gone = true;
    if (matchMedia('(prefers-reduced-motion: reduce)').matches) return n.remove();
    n.animate([{ opacity: 1 }, { opacity: 0, transform: 'scale(.6)' }], { duration: 280, easing: 'ease-in', fill: 'forwards' });
    setTimeout(() => n.remove(), 280);
  });
  $('#finder .status').textContent = `${files.length} 个项目，${fmt(S.free)} 可用`;
}

// ---------------------------------------------------------------- 操作
const busy = () => S.action === 'running';
const needsQuit = go => { if (S.wxRunning) S.quit = go; return S.wxRunning; };
function moveToQuarantine(gb) {
  const file = kinds.find(k => k[0] === 'file');
  if (!gb || !file) return;
  let rest = gb;
  for (let i = file[3].length - 1; i >= 0 && rest > 0; i--) { const cut = Math.min(rest, file[3][i]); file[3][i] -= cut; rest -= cut; }
  S.wx.quarantine.unshift({ gb, kinds: [[file, [gb]]] });
}
const DO = {
  page: id => { S.page = id; S.quit = null; }, settings: () => { S.settings = !S.settings; }, login: () => { S.login = !S.login; },
  reset: () => { clearInterval(timer); const page = S.page; WECHAT = WECHAT_DATA(); kinds = WECHAT.flatMap(([, list]) => list); S = START(); S.page = page; },
  open: i => { const t = S.groups[i].title; S.open.has(t) ? S.open.delete(t) : S.open.add(t); },
  group: i => { if (busy()) return; const g = S.groups[i], on = !g.items.every(x => x.on); g.items.forEach(x => { x.on = on; }); S.action = 'idle'; },
  item: (i, k) => { if (busy()) return; const x = S.groups[i].items[k]; x.on = !x.on; S.action = 'idle'; },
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
  kind: id => { S.wx.on.has(id) ? S.wx.on.delete(id) : S.wx.on.add(id); S.wx.message = null; },
  quit: () => { const go = S.quit; S.quit = null; S.wxRunning = false; go(); }, noquit: () => { S.quit = null; },
  // 演示里按整类移走；应用会按所选的时间范围逐个文件移
  move: () => needsQuit(() => DO.move()) || (() => {
    const w = S.wx, gb = wxPicked(), moved = kinds.filter(k => w.on.has(k[0])).map(k => [k, k[3].length > 1 ? w.age : 0]);
    w.quarantine.unshift({ gb, kinds: moved.map(([k, from]) => [k, k[3].splice(from)]) });
    moved.forEach(([k]) => { if (!k[3].length) w.gone.add(k[0]); });
    w.on = new Set(['cache', 'thumb', 'hd']); w.purging = false;
    w.message = [`已移走 ${fmt(gb)}`, '可在隔离区还原或删除'];
  })(),
  restore: () => needsQuit(() => DO.restore()) || (() => {
    const all = S.wx.quarantine.splice(0);
    all.forEach(q => q.kinds.forEach(([k, sizes]) => { k[3].push(...sizes); S.wx.gone.delete(k[0]); }));
    S.wx.message = ['已还原', fmt(all.reduce((t, q) => t + q.gb, 0))]; S.wx.purging = false;
  })(),
  purge: () => { S.wx.purging = !S.wx.purging; },
  drop: () => {
    const gb = S.wx.quarantine.splice(0).reduce((t, q) => t + q.gb, 0);
    S.free += gb; S.wx.purging = false; S.wx.message = [`已删除 ${fmt(gb)}`, '空间已释放'];
  },
  save: () => { S.saved = '已保存，2 个模型可用'; },
  wxdone: () => { S.wx.message = null; },
  browse: id => { S.browse = id || null; S.quit = null; }, share: () => { S.share = !S.share; },
  file: (id, n) => { const f = S.lists[id]; f.on.has(+n) ? f.on.delete(+n) : f.on.add(+n); f.message = null; },
  pick: id => { const f = S.lists[id]; f.on = new Set(f.rows.filter(r => r.v === 'del').map(r => r.id)); f.offered = true; },
  filedone: id => { S.lists[id].message = null; },
  filemove: id => {
    const f = S.lists[id], gone = f.rows.filter(r => f.on.has(r.id)), wx = gone.filter(r => r.place.startsWith('微信'));
    if (wx.length && needsQuit(() => DO.filemove(id))) return;
    f.on = new Set();
    // 同一个微信文件会出现在两个列表里，一起去掉
    Object.values(S.lists).forEach(l => {
      l.rows = l.rows.filter(r => !(l === f ? gone : wx).some(g => g.name === r.name && g.place === r.place));
      l.on = new Set(l.rows.filter(r => l.on.has(r.id)).map(r => r.id));
      l.rows.forEach(r => { if (r.dup && l.rows.filter(x => x.dup === r.dup).length < 2) { r.dup = 0; if (r.v === 'keep') r.why = '近 3 个月的文件'; } });
      if (l.filter === 'dup' && !l.rows.some(r => r.dup)) l.filter = 'all';
    });
    moveToQuarantine(wx.reduce((t, r) => t + r.mb, 0) / 1000);
    f.message = [`已移走 ${fmt(gone.reduce((t, r) => t + r.mb, 0) / 1000)}`, id === 'wx' ? '可在微信页还原' : '在废纸篓和微信隔离区'];
  },
};
panel.addEventListener('click', e => {
  const b = e.target.closest('[data-do]');
  if (!b || b.disabled) return;
  const [name, ...args] = b.dataset.do.split(':');
  DO[name](...args);
  render();
  if (name === 'reset') panel.querySelector('[data-do=reset]').classList.add('spin');
});
panel.addEventListener('change', e => {
  const { dataset, value } = e.target;
  if ('age' in dataset) S.wx.age = +value;
  else if ('filter' in dataset) S.lists[dataset.filter].filter = value;
  else if ('model' in dataset) S.model = value;
  else if ('days' in dataset) S.days = +value;
  else return;
  render();
});
// ---------------------------------------------------------------- 滚动到哪一节，面板就切到哪一页
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const chapters = [...document.querySelectorAll('.chapter')];
let shown = chapters[0];
function show(chapter) {
  const to = chapter.dataset.show, before = panel.dataset.key;
  shown = chapter;
  S.settings = to === 'settings'; S.browse = null; S.quit = null;
  if (to !== 'settings') S.page = to;
  render();
  if (before !== panel.dataset.key && !reduced.matches) {
    panel.querySelectorAll('.module, .info, .pill').forEach(n => n.animate([{ opacity: .25 }, { opacity: 1 }], { duration: 260, easing: 'ease-out' }));
  }
}
const wide = matchMedia('(min-width: 961px)');
const follow = new IntersectionObserver(list => {
  const hit = list.find(e => e.isIntersecting);
  if (hit && wide.matches && hit.target !== shown) show(hit.target);
}, { rootMargin: '-50% 0px -50% 0px' });
chapters.forEach(c => follow.observe(c));
// 窄屏放不下常驻的面板，改成按钮
document.querySelectorAll('.peek').forEach(b => {
  b.onclick = () => {
    openPanel(true); show(b.closest('.chapter'));
    panel.scrollIntoView({ block: 'start', behavior: reduced.matches ? 'auto' : 'smooth' });
  };
});

// ---------------------------------------------------------------- 扫描速度：三条按真实时间一起走
const races = [...document.querySelectorAll('#bars [data-t]')].map(n => ({ t: +n.dataset.t, bar: n.querySelector('i'), num: n.querySelector('b') }));
const longest = races[0].t;
let race = 0;
function drawRace(now) {
  races.forEach(({ t, bar, num }) => {
    const at = Math.min(now, t);
    bar.style.width = `max(3px, ${at / longest * 100}%)`;
    num.textContent = `${at === t ? t : at.toFixed(1)} s`;
  });
}
function runRace() {
  cancelAnimationFrame(race);
  const start = performance.now();
  (function frame() {
    const now = (performance.now() - start) / 1000;
    drawRace(now);
    if (now < longest) race = requestAnimationFrame(frame);
  })();
}
drawRace(longest);
$('#replay').onclick = runRace;

function openPanel(on) {
  panel.classList.toggle('closed', !on);
  $('#broom').setAttribute('aria-expanded', String(on));
}
$('#broom').onclick = () => openPanel(panel.classList.contains('closed'));

$('#copy').onclick = async () => {
  try { await navigator.clipboard.writeText($('#cmd').textContent); } catch { return; }
  $('#copy').textContent = lang === 'en' ? 'Copied' : '已复制';
  setTimeout(() => { $('#copy').textContent = lang === 'en' ? EN.copy : ZH.copy; }, 1500);
};

// 版本号跟着最新 release 走，取不到就用页面里写的
fetch('https://api.github.com/repos/winbeau/sweep/releases/latest').then(r => r.ok ? r.json() : null)
  .then(r => { if (r?.tag_name) $('#version').textContent = r.tag_name.replace(/^v/, ''); }).catch(() => {});

applyLang();
render();
})();
