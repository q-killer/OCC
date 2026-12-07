import { DEFAULTS } from './rules.js';
const $ = (id) => document.getElementById(id);

const LABELS = {
  radius_miles: 'Radius from home (miles, one way)', floor_rate: 'Floor ($/hour)', min_hours: 'Minimum hours',
  target_rate: 'Your rate ($/hour; first block = rate x minimum hours)', dispatch_fee: 'Dispatch fee per trip ($)', dispatch_free_miles: 'Miles the dispatch fee covers',
  per_mile: '$ per mile after that', round_trip: 'Count miles round trip', road_factor: 'Road factor',
  busy_buffer_minutes: 'Gap kept around assigned work (min)', request_if_at_target: 'Posting already covers rate + dispatch: request as posted',
  auto: 'Automatic checks (false = only when you press Check now)', mode: 'Mode (dry = tell me only; live comes next)', poll_minutes: 'Check every (minutes)', active_hours: 'Active hours',
  daily_counter_cap: 'Most counters per day',
  assigned_watch: 'Look after assigned work (holds, messages, confirms, closeouts)',
  confirm_hours: 'Flag unconfirmed work this many hours ahead', late_minutes: 'Flag not checked in after (minutes)',
  closeout_hours: 'Flag not submitted after checkout (hours)', reply_minutes: 'Tell me about buyer messages after (minutes)',
  nudge_hours: 'Flag my unanswered questions after (hours)', digest_time: 'Daily summary at (HH:MM, inside active hours)'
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

const escHtml = (t) => String(t ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const newCode = () => { const a = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789', r = crypto.getRandomValues(new Uint8Array(10));
  return Array.from(r, (b) => a[b % a.length]).join(''); };
let pollTimer = null;

async function load() {
  const s = await chrome.storage.local.get(['rules', 'settings', 'tg_code', 'tg_chat', 'tg_name', 'tg_token']);
  let code = s.tg_code;
  if (!code || !/^[A-Za-z0-9]{10}$/.test(code)) { code = newCode(); await chrome.storage.local.set({ tg_code: code }); }
  $('qrFather').innerHTML = qrSvg('https://t.me/BotFather', 120);
  $('token').placeholder = s.tg_token ? 'saved (hidden)' : '123456789:AA...';
  $('tgmsg').innerHTML = s.tg_chat ? `<span class="ok">Paired with ${escHtml(s.tg_name)}.</span>` : (s.tg_token ? 'Token saved. Now scan the code below.' : 'Not set up yet.');
  if (s.tg_token && !s.tg_chat) showPairCode(code); else $('step3').classList.add('hidden');
  $('rules').innerHTML = ''; $('settings').innerHTML = '';
  for (const [k, v] of Object.entries({ ...DEFAULTS, ...(s.rules || {}) })) field($('rules'), k, v);
  for (const [k, v] of Object.entries(s.settings || {})) field($('settings'), k, v);
}

const ask = async (type) => chrome.runtime.sendMessage({ type });

// Shows the QR code that opens the bot with this code, then checks every 3 seconds until Start was tapped.
async function showPairCode(code) {
  const b = await ask('bot');
  if (!b || !b.ok) { $('tgmsg').innerHTML = `<span class="bad">${escHtml((b && b.why) || 'Telegram did not answer.')}</span>`; return; }
  const link = `https://t.me/${b.bot}?start=${code}`;
  $('qrPair').innerHTML = qrSvg(link, 170);
  $('pairLink').href = link;
  $('step3').classList.remove('hidden');
  clearInterval(pollTimer);
  const t0 = Date.now();
  pollTimer = setInterval(async () => {
    if (Date.now() - t0 > 20 * 60000) { clearInterval(pollTimer); $('pairWait').textContent = 'Stopped waiting: reload this page to try again.'; return; }
    const r = await ask('pair');
    if (r && r.ok) { clearInterval(pollTimer); $('step3').classList.add('hidden'); $('tgmsg').innerHTML = `<span class="ok">Paired with ${escHtml(r.name)}. Check Telegram.</span>`; }
    else $('pairWait').textContent = (r && r.why) || '';
  }, 3000);
}

$('save-token').onclick = async () => {
  const t = $('token').value.trim();
  if (!/^\d+:[\w-]{30,}$/.test(t)) { $('tgmsg').textContent = "That doesn't look like a bot token (numbers:letters)."; return; }
  await chrome.storage.local.set({ tg_token: t, tg_chat: null, tg_name: null, tg_code: newCode() });
  $('token').value = '';
  load();
};
$('test').onclick = async () => {
  const r = await ask('test');
  $('tgmsg').innerHTML = r.ok ? '<span class="ok">Sent. Check your phone.</span>' : `<span class="bad">${r.why || 'Not paired yet.'}</span>`;
};
$('unpair').onclick = async () => {
  clearInterval(pollTimer);
  await chrome.storage.local.set({ tg_token: null, tg_chat: null, tg_name: null, tg_code: null });
  load();
};
$('save').onclick = async () => {
  try {
    const rules = read($('rules')), settings = read($('settings'));
    if (!/^\d\d:\d\d-\d\d:\d\d$/.test(settings.active_hours)) throw new Error('Active hours look like 06:00-20:00');
    if (settings.poll_minutes < 5) throw new Error('Check at most every 5 minutes');
    if (settings.digest_time !== undefined && !/^\d\d:\d\d$/.test(settings.digest_time)) throw new Error('Daily summary time looks like 07:00');
    await chrome.storage.local.set({ rules, settings });
    $('msg').innerHTML = '<span class="ok">Saved.</span>';
  } catch (e) { $('msg').innerHTML = `<span class="bad">${e.message}</span>`; }
};
load();
