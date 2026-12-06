import { DEFAULTS } from './rules.js';
const $ = (id) => document.getElementById(id);

const LABELS = {
  radius_miles: 'Radius from home (miles, one way)', floor_rate: 'Floor ($/hour)', min_hours: 'Minimum hours',
  target_rate: 'Your rate ($/hour; first block = rate x minimum hours)', dispatch_fee: 'Dispatch fee per trip ($)', dispatch_free_miles: 'Miles the dispatch fee covers',
  per_mile: '$ per mile after that', round_trip: 'Count miles round trip', road_factor: 'Road factor',
  busy_buffer_minutes: 'Gap kept around assigned work (min)', request_if_at_target: 'Posting already covers rate + dispatch: request as posted',
  mode: 'Mode (dry = tell me only; live comes next)', poll_minutes: 'Check every (minutes)', active_hours: 'Active hours',
  daily_counter_cap: 'Most counters per day'
};

function field(box, key, val) {
  const wrap = document.createElement('div');
  const lab = document.createElement('label'); lab.textContent = LABELS[key] || key;
  let inp;
  if (typeof val === 'boolean') { inp = document.createElement('select'); inp.innerHTML = '<option>true</option><option>false</option>'; inp.value = String(val); }
  else if (key === 'mode') { inp = document.createElement('select'); inp.innerHTML = '<option>dry</option>'; inp.value = 'dry'; }   // live arrives with the counter format
  else { inp = document.createElement('input'); inp.value = val; }
  inp.dataset.key = key; inp.dataset.kind = typeof val;
  wrap.append(lab, inp); box.append(wrap);
}

function read(box) {
  const o = {};
  for (const el of box.querySelectorAll('[data-key]')) {
    const k = el.dataset.key, kind = el.dataset.kind;
    o[k] = kind === 'number' ? Number(el.value) : kind === 'boolean' ? el.value === 'true' : el.value.trim();
    if (kind === 'number' && !Number.isFinite(o[k])) throw new Error(`${LABELS[k]} must be a number`);
  }
  return o;
}

async function load() {
  const s = await chrome.storage.local.get(['rules', 'settings', 'tg_code', 'tg_chat', 'tg_name', 'tg_token']);
  let code = s.tg_code;
  if (!code) { code = String(crypto.getRandomValues(new Uint32Array(1))[0] % 900000 + 100000); await chrome.storage.local.set({ tg_code: code }); }
  $('code').textContent = `/pair ${code}`;
  $('token').placeholder = s.tg_token ? 'saved (hidden)' : '123456789:AA...';
  $('tgmsg').innerHTML = s.tg_chat ? `<span class="ok">Paired with ${s.tg_name}.</span>` : 'Not paired yet.';
  $('rules').innerHTML = ''; $('settings').innerHTML = '';
  for (const [k, v] of Object.entries({ ...DEFAULTS, ...(s.rules || {}) })) field($('rules'), k, v);
  for (const [k, v] of Object.entries(s.settings || {})) field($('settings'), k, v);
}

const ask = async (type) => chrome.runtime.sendMessage({ type });

$('save-token').onclick = async () => {
  const t = $('token').value.trim();
  if (!/^\d+:[\w-]{30,}$/.test(t)) { $('tgmsg').textContent = "That doesn't look like a bot token (numbers:letters)."; return; }
  await chrome.storage.local.set({ tg_token: t, tg_chat: null, tg_name: null });
  $('token').value = ''; $('tgmsg').textContent = 'Token saved. Now send the /pair message to your bot and press Pair.';
  load();
};
$('pair').onclick = async () => {
  const r = await ask('pair');
  $('tgmsg').innerHTML = r.ok ? `<span class="ok">Paired with ${r.name}. Check Telegram.</span>` : `<span class="bad">${r.why}</span>`;
};
$('test').onclick = async () => {
  const r = await ask('test');
  $('tgmsg').innerHTML = r.ok ? '<span class="ok">Sent. Check your phone.</span>' : `<span class="bad">${r.why || 'Not paired yet.'}</span>`;
};
$('unpair').onclick = async () => {
  await chrome.storage.local.set({ tg_token: null, tg_chat: null, tg_name: null, tg_code: null });
  load();
};
$('save').onclick = async () => {
  try {
    const rules = read($('rules')), settings = read($('settings'));
    if (!/^\d\d:\d\d-\d\d:\d\d$/.test(settings.active_hours)) throw new Error('Active hours look like 06:00-20:00');
    if (settings.poll_minutes < 5) throw new Error('Check at most every 5 minutes');
    await chrome.storage.local.set({ rules, settings });
    $('msg').innerHTML = '<span class="ok">Saved.</span>';
  } catch (e) { $('msg').innerHTML = `<span class="bad">${e.message}</span>`; }
};
load();
