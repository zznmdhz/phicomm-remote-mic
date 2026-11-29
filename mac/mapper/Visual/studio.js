'use strict';
const by = id => document.getElementById(id);
// Key hit boxes in the bundled 269 × 950 schematic's coordinate system.
const keys = [
  ['power','OTT 电源','电源','power',null,28,111,60,60],
  ['power_tv','TV 电源','电源','power',null,179,111,60,60],
  ['up','方向上','方向环','↑','↑',109,185,48,48],
  ['left','方向左','方向环','←','←',26,268,48,48],
  ['ok','确认 / OK','方向环','OK',null,75,234,116,116],
  ['right','方向右','方向环','→','→',192,268,48,48],
  ['down','方向下','方向环','↓','↓',109,351,48,48],
  ['back','返回','功能键','↶',null,26,424,61,61],
  ['voice','语音键','功能键','mic',null,102,424,61,61],
  ['volup','音量加','音量键','+',null,180,424,61,61],
  ['home','主页','功能键','⌂',null,26,510,61,61],
  ['menu','菜单','功能键','≡',null,102,510,61,61],
  ['voldown','音量减','音量键','−',null,180,510,61,61]
].map(([id,label,group,glyph,overlay,x,y,w,h]) => ({id,label,group,glyph,overlay,x,y,w,h}));
const standard = new Map(keys.map(key => [key.id,key]));
const hotspots = new Map();
const keyDialog = by('key-dialog');
const targetField = by('target');
const picker = by('target-picker'), trigger = by('target-trigger');
const queryField = by('picker-query'), choices = by('picker-choices');
const drafts = new Map();
let state, selected = 'up', busy = false, first = true, learning = false;
const cancelButton = by('cancel-changes');
const line = by('selection-line');
const scene = by('mapping-layout');
const mappingCard = by('mapping-card');

function drawConnection() {
  if (!line || !scene || !mappingCard) return;
  const active = hotspots.get(selected);
  const frame = scene.getBoundingClientRect();
  const card = mappingCard.getBoundingClientRect();
  const key = active?.getBoundingClientRect();
  const show = key && key.width && frame.width && card.left > key.right + 25;
  line.toggleAttribute('hidden',!show);
  if (!show) return;
  const x = key.right - frame.left - 1;
  const y = key.top + key.height / 2 - frame.top;
  const edge = card.left - frame.left + 1;
  const endY = card.top - frame.top + Math.min(card.height - 35, Math.max(70, y + 28 - (card.top - frame.top)));
  const elbow = edge - Math.min(48,(edge - x) * .4);
  const shape = `M ${x} ${y} H ${elbow} L ${edge} ${endY}`;
  line.setAttribute('viewBox',`0 0 ${frame.width} ${frame.height}`);
  by('selection-soft').setAttribute('d',shape);
  by('selection-path').setAttribute('d',shape);
  by('selection-dot').setAttribute('cx', key.right + (elbow - x)*.34 - frame.left);
  by('selection-dot').setAttribute('cy',y);
}

function create(tag, text) {
  const e = document.createElement(tag);
  if (text !== undefined) e.textContent = text;
  return e;
}
function makeIcon(type) {
  if (type !== 'mic' && type !== 'power') return document.createTextNode(type);
  const svg = document.createElementNS('http://www.w3.org/2000/svg','svg');
  svg.setAttribute('viewBox','0 0 24 24'); svg.setAttribute('fill','none');
  const path = document.createElementNS(svg.namespaceURI,'path');
  path.setAttribute('d', type === 'mic' ? 'M9 5a3 3 0 0 1 6 0v7a3 3 0 0 1-6 0V5Zm-3 6v1a6 6 0 0 0 12 0v-1m-6 7v4m-3 0h6' : 'M12 2v10m4.9-6.9a8 8 0 1 1-9.8 0');
  path.setAttribute('stroke','currentColor'); path.setAttribute('stroke-width','1.65'); path.setAttribute('stroke-linecap','round');
  svg.append(path); return svg;
}
const allRows = () => state?.rows || [];
function rowFor(id) {
  if (id === 'power_tv') return allRows().find(r => r.id === id || r.label === 'TV 电源');
  return allRows().find(r => r.id === id);
}
function descriptor(id) {
  const key = standard.get(id);
  const row = rowFor(id);
  return key || {id, label:row?.label || '实体按键', group:'扩展键', glyph:'+'};
}
function getChoices() {
  const ids = new Set(keys.map(k => k.id));
  for (const row of allRows()) {
    if (!row || row.id === rowFor('power_tv')?.id) continue;
    ids.add(row.id);
  }
  return Array.from(ids, descriptor);
}
function closeDialog() { if (keyDialog.open) keyDialog.close(); }
function status(text, kind = 'info') {
  const e = by('notice'); e.textContent = text; e.dataset.kind = kind; e.hidden = !text;
}
function selectKey(id) {
  if (busy) return;
  closePicker();
  selected = id; status(''); closeDialog(); render();
  if (matchMedia('(max-width:650px)').matches) {
    by('key-name').scrollIntoView({block:'nearest',behavior:matchMedia('(prefers-reduced-motion: reduce)').matches ? 'instant':'smooth'});
  }
}
for (const key of keys) {
  const b = create('button'); b.type = 'button'; b.className = 'hotspot'; b.dataset.key = key.id;
  b.title = key.label; b.setAttribute('aria-label',key.label); b.setAttribute('aria-pressed','false');
  b.style.left = `${key.x / 269 * 100}%`; b.style.top = `${key.y / 950 * 100}%`;
  b.style.width = `${key.w / 269 * 100}%`; b.style.height = `${key.h / 950 * 100}%`;
  if (key.overlay) { const g = create('span',key.overlay); g.className = 'remote-glyph'; g.setAttribute('aria-hidden','true'); b.append(g); }
  b.addEventListener('click',() => selectKey(key.id));
  by('remote').append(b); hotspots.set(key.id,b);
}
function updateChoices() {
  if (!keyDialog.open) return;
  const grid = by('key-grid');
  grid.replaceChildren(...getChoices().map(key => {
    const row = rowFor(key.id); const label = key.label + (row?.target != null ? ' · '+state.targets[row.target] : '');
    const b = create('button',label); b.type='button'; b.className = 'neutral';
    b.classList.toggle('active',key.id === selected); b.title=label;
    b.addEventListener('click',() => selectKey(key.id)); return b;
  }));
}
function renderTarget(row, allowed) {
  const stored = row?.target != null ? String(row.target) : '';
  if (state?.targets && targetField.options.length <= 1) {
    for (const [code,name] of Object.entries(state.targets)) {
      const option = create('option',name); option.value = code; targetField.append(option);
    }
  }
  targetField.value = drafts.get(selected) ?? stored;
  targetField.disabled = !allowed;
  if (trigger) {
    trigger.disabled = !allowed;
    renderPickerCaption();
    if (!allowed) closePicker();
  }
  by('save').disabled = !allowed || targetField.value === stored;
  if (cancelButton) cancelButton.disabled = busy || !drafts.has(selected);
}
function render() {
  const rows = allRows(); const key = descriptor(selected); const row = rowFor(selected);
  const mode = state?.hermes;
  const preset = mode?.enabled ? mode.actions[row?.source] : null;
  const connected = state?.status === 'connected'; const enabled = connected && !busy && !mode?.enabled;
  const modeButton = by('hermes-mode'), modeDetail = by('hermes-detail');
  modeButton.hidden = modeDetail.hidden = !mode;
  modeButton.disabled = busy;
  modeButton.setAttribute('aria-pressed', String(Boolean(mode?.enabled)));
  modeButton.textContent = mode?.enabled ? '切回普通模式' : '启用 Hermes 模式';
  modeDetail.textContent = mode?.enabled ? (mode.detail || 'Hermes 模式已保存 · 仅在 Hermes 前台启用') : '普通模式';
  const mapped = rows.filter(r => r.target != null).length;
  const known = rows.filter(r => r.observed).length;
  const hasTarget = row?.target != null;
  const rawKnown = row?.source != null;

  const noReport = row?.capture_status === 'no_bluetooth_report';
  by('connection').dataset.kind = state?.status || 'pending';
  by('connection').title = state?.message || '';
  by('connection-label').textContent = connected ? '遥控器已连接' : state?.status === 'conflict' ? '请检查连接' : state?.status === 'offline' ? '遥控器未就绪' : '检查连接中';
  by('stats').textContent = state ? `${known} 个已识别 · ${mapped} 个已自定义` : '读取按键中';
  for (const [id,button] of hotspots) {
    const r = rowFor(id); const caption = descriptor(id).label;
    button.disabled = busy; button.setAttribute('aria-pressed', String(id === selected));
    button.classList.toggle('is-configured',r?.target != null);
    button.title = caption + (r?.target != null ? ` → ${state.targets[r.target]}` : '');
    button.setAttribute('aria-label',button.title);
  }
  by('key-name').textContent = key.label;
  by('key-group').textContent = key.group;
  by('selected-glyph').replaceChildren(makeIcon(key.glyph));
  by('source-name').textContent = rawKnown ? row.source_name : noReport ? '未收到蓝牙信号' : '待识别';
  by('source-quality').textContent = noReport ? '本机短按实测' : row?.evidence && row.evidence !== '待识别' ? row.evidence : '尚未收到实体键码';
  by('output-name').textContent = hasTarget ? (state.targets[row.target] || '自定义键') : (rawKnown ? row.source_name : '保持原样');
  by('output-name').dataset.custom = String(hasTarget);
  by('output-quality').textContent = hasTarget ? (connected ? '自定义 · 已保存' : '已保存 · 等待设备') : '未改动';
  by('hint').textContent = !state ? '等待 Mini 读取遥控器。' : !connected ? state.message : noReport ? '这次短按没有向 Mini 发来可识别的蓝牙报告，暂时无法映射。' : !rawKnown ? '先点「识别实体键」，再按一下遥控器上的同一颗键。' : !row.can_map ? '已识别这个按键，但尚未验证它的重映射输出。' : !row.observed && key.group === '方向环' ? '这是方向键的参考值。可以先用，也可以按实体键确认。' : '选好新键后点「保存」，设置会保存在本机。';
  if (mode?.enabled) {
    if (preset) {
      by('output-name').textContent = preset;
      by('output-quality').textContent = 'Hermes 模式';
    }
    by('hint').textContent = selected === 'menu' ? '快捷引导最新排队消息尚未接入，菜单键保持原样。' : '普通映射已保留。要改普通映射，请先切回普通模式。';
  }
  renderTarget(row, enabled && row?.can_map === true);
  by('learn').disabled = !enabled;
  by('learn').textContent = learning ? '等待按键…' : row?.observed ? '重新识别' : '识别实体键';
  by('reset-one').disabled = !enabled || !hasTarget;
  by('reset-all').disabled = !enabled || !mapped;
  by('other-keys').disabled = busy;
  by('add-key').disabled = !enabled;
  drawConnection();
}
let serial = 0;
async function refresh() {
  if (busy) return;
  const ticket = ++serial;
  try {
    const res = await fetch('/api/state',{cache:'no-store'});
    if (!res.ok) throw new Error('无法读取本机映射配置。');
    const next = await res.json();
    if (ticket !== serial || busy) return;
    state = next;
    if (first) { const custom = next.rows.find(r => r.target != null); if (custom) selected = custom.id === rowFor('power_tv')?.id ? 'power_tv' : custom.id; first = false; }
    render();
  } catch (err) {
    if (ticket !== serial || busy) return;
    state = {...state,status:'offline',message:err.message}; render();
  }
}
async function post(url, data, waiting, done) {
  if (busy || !state?.nonce || (url !== '/api/hermes' && state.status !== 'connected')) return;
  busy = true; learning = url === '/api/learn'; ++serial; status(waiting); render();
  try {
    const res = await fetch(url,{method:'POST',headers:{'Content-Type':'application/json','X-N1-Nonce':state.nonce},body:JSON.stringify(data)});
    const result = await res.json();
    if (!res.ok) throw new Error(result.error || '操作未保存。');
    if (result.rows) state = {...result,nonce:state.nonce};
    done(result);
  } catch (err) { status(err.message,'error'); }
  finally { busy = false; learning = false; render(); await refresh(); }
}
function applyMapping(reset = false) {
  const id = selected;
  const row = rowFor(id); if (!row) return;
  const value = reset ? '' : targetField.value;
  if (String(row.target ?? '') === value) return;
  post('/api/map',{id:row.id,target:value ? Number(value) : null},'正在保存并核对系统映射…',() => {
    drafts.delete(id);
    status(value ? `已保存：${descriptor(id).label} → ${state.targets[value]}` : `「${descriptor(id).label}」已恢复原始行为。`,'success');
  });
}
function learnKey(id, newLabel) {
  const row = id === 'new' ? undefined : rowFor(id);
  const label = newLabel || descriptor(id).label;
  if (id !== 'new' && id !== 'power_tv' && !row) return;
  const visualId = id === 'power_tv' || (id === 'new' && label === 'TV 电源') ? 'power_tv' : id;
  if (id === 'new' && label === 'TV 电源' && rowFor('power_tv')) { selectKey('power_tv'); status('TV 电源已经在图上，可以从这里重新识别。'); return; }
  closeDialog();
  post('/api/learn',{id:row?.id || 'new',label},`正在等「${label}」：短按一次遥控器上的实体键。`,result => {
    selected = visualId === 'power_tv' ? visualId : result.id;
    drafts.delete(selected); by('extra-name').value = '';
    status(`已识别「${label}」。`,'success');
  });
}
targetField.addEventListener('change',() => {
  const stored = String(rowFor(selected)?.target ?? '');
  if (targetField.value === stored) drafts.delete(selected); else drafts.set(selected,targetField.value);
  by('save').disabled = targetField.disabled || targetField.value === stored;
  renderPickerCaption();
  if (cancelButton) cancelButton.disabled = busy || !drafts.has(selected);
});
cancelButton?.addEventListener('click',() => {drafts.delete(selected); status(''); render();});
by('close-keys')?.addEventListener('click',closeDialog);
if (scene && mappingCard) {
  const watchLayout = new ResizeObserver(drawConnection);
  for (const area of [scene, mappingCard, by('remote')]) watchLayout.observe(area);
}
by('hermes-mode').addEventListener('click',() => {
  if (!state?.hermes) return;
  const enabled = !state.hermes.enabled;
  post('/api/hermes',{enabled},'正在切换模式…',() => status(enabled ? 'Hermes 模式已开启。网页可关闭。' : '已切回普通模式。','success'));
});
by('save').addEventListener('click',() => applyMapping());
by('reset-one').addEventListener('click',() => applyMapping(true));
by('learn').addEventListener('click',() => learnKey(selected));
by('other-keys').addEventListener('click',() => { keyDialog.showModal(); updateChoices(); });
by('add-key').addEventListener('click',() => { const name = by('extra-name').value.trim(); if (!name) return by('extra-name').focus(); learnKey('new',name); });
by('extra-name').addEventListener('keydown',e => { if (e.key === 'Enter') by('add-key').click(); });
by('reset-all').addEventListener('click',() => {
  if (!confirm('恢复所有按键的原始行为？已识别的按键会保留。')) return;
  closeDialog(); post('/api/restore',{},'正在恢复并核对系统映射…',() => {drafts.clear(); status('所有按键已恢复默认。','success');});
});
const commonKeys = ['Esc','回车','Tab','空格','退格','Delete','方向上','方向下','方向左','方向右'];
const aliases = {Esc:'escape 退出',回车:'enter return',Tab:'制表',空格:'space',退格:'backspace',Delete:'del 删除',方向上:'up ↑',方向下:'down ↓',方向左:'left ←',方向右:'right →'};
function pickerOpen() {return Boolean(picker?.matches(':popover-open'));}
function closePicker(focus = false) {
  if (!pickerOpen()) return;
  picker.hidePopover();
  if (focus && !trigger.disabled) trigger.focus({preventScroll:true});
}
function renderPickerCaption() {if (trigger) by('target-caption').textContent = state?.targets?.[targetField.value] || '保持原始行为';}
function positionPicker() {
  if (!pickerOpen()) return;
  const b = trigger.getBoundingClientRect();
  if (b.bottom < 0 || b.top > innerHeight) return closePicker();
  const m = 10, gap = 6, cap = 272, below = innerHeight-b.bottom-gap-m, above = b.top-gap-m;
  const up = below < cap && above > below;
  const width = Math.min(Math.max(b.width,200),innerWidth-m*2);
  picker.style.width = `${width}px`;
  picker.style.maxHeight = `${Math.max(0,Math.min(cap,up ? above : below))}px`;
  picker.style.left = `${Math.min(Math.max(b.left,m),innerWidth-width-m)}px`;
  picker.style.top = up ? 'auto' : `${b.bottom+gap}px`;
  picker.style.bottom = up ? `${innerHeight-b.top+gap}px` : 'auto';
}
function drawPicker() {
  const q = queryField.value.trim().toLowerCase();
  const entries = [['','保持原始行为'],...Object.entries(state?.targets || {})];
  const out = document.createDocumentFragment();
  const group = (title, rows) => {
    if (title) {const heading = create('div',title); heading.className='picker-group'; out.append(heading);}
    for (const [value,name] of rows) {
      const item = create('button',name); item.type='button'; item.className='picker-choice'; item.dataset.value=value;
      item.setAttribute('aria-pressed',String(targetField.value===value)); out.append(item);
    }
  };
  if (q) group('',entries.filter(([,name]) => `${name} ${aliases[name] || ''}`.toLowerCase().includes(q)));
  else {
    group('常用按键',commonKeys.flatMap(name => entries.filter(row => row[1]===name)));
    group('其他按键',entries.filter(([,name]) => !commonKeys.includes(name)));
  }
  if (!out.childNodes.length) {const empty=create('p','没有找到这个按键'); empty.className='picker-empty'; out.append(empty);}
  choices.replaceChildren(out); choices.scrollTop=0;
}
function useChoice(item) {
  if (!item || targetField.disabled) return;
  targetField.value=item.dataset.value;
  targetField.dispatchEvent(new Event('change'));
  closePicker(true);
}
if (picker && typeof picker.showPopover==='function') {
  trigger.addEventListener('click',() => {
    if (pickerOpen()) return closePicker(true);
    queryField.value=''; drawPicker(); picker.showPopover({source:trigger}); positionPicker(); queryField.focus({preventScroll:true});
  });
  picker.addEventListener('toggle',() => trigger.setAttribute('aria-expanded',String(pickerOpen())));
  queryField.addEventListener('input',drawPicker);
  choices.addEventListener('click',e => useChoice(e.target.closest('.picker-choice')));
  picker.addEventListener('keydown',e => {
    if (e.key==='Escape') {e.preventDefault(); closePicker(true); return;}
    const items=[...choices.querySelectorAll('button')];
    if (e.target===queryField && e.key==='Enter' && items.length) {e.preventDefault(); useChoice(items[0]); return;}
    if (e.key!=='ArrowDown' && e.key!=='ArrowUp') return;
    const at=items.indexOf(document.activeElement);
    const next=e.key==='ArrowDown' ? items[at+1] : at>=1 ? items[at-1] : queryField;
    if (next) {e.preventDefault(); next.focus();}
  });
  window.addEventListener('resize',positionPicker);
  window.addEventListener('scroll',positionPicker,{passive:true});
} else if (trigger) {trigger.hidden=true; targetField.hidden=false;}
render(); void refresh();
setInterval(() => {if (!document.hidden && !keyDialog.open && !pickerOpen() && document.activeElement !== targetField) void refresh();},4200);
