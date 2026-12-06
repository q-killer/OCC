// background.js - the watcher. Every poll_minutes (17) inside active_hours it reads your Available and Routed work and
// your Assigned work from Field Nation (with your own login, from your own Chrome), applies rules.js and tells
// you on Telegram about anything worth taking. Talks only to app.fieldnation.com and api.telegram.org.
//
// Mode "dry" (default): decides and tells you what it would do; sends nothing to Field Nation.
// Mode "live": not available yet - the counter-offer format is learned from one real counter you approve first.
import { DEFAULTS, decide } from './rules.js';
import { normalize, distances, busyFrom } from './normalize.js';

const FN = 'https://app.fieldnation.com';
const ALARM = 'occ-fn-check';
const get = (k) => chrome.storage.local.get(k);
const set = (o) => chrome.storage.local.set(o);
// auto: checks on a timer. Off until you switch it on (popup), so a fresh install never polls before you set it up.
const SETTINGS = { auto: false, mode: 'dry', poll_minutes: 17, active_hours: '06:00-20:00', daily_counter_cap: 6 };

chrome.runtime.onInstalled.addListener(async () => {
  const s = await get(['rules', 'settings']);
  const settings = { ...SETTINGS, ...(s.settings || {}) };
  if (settings.poll_minutes === 5) settings.poll_minutes = 17;          // v0.2 default -> 17 minutes
  const rules = { ...DEFAULTS, ...(s.rules || {}) };
  for (const k of ['travel_min', 'travel_free_miles', 'travel_per_mile', 'travel_round_trip']) delete rules[k];
  await set({ rules, settings });
  await schedule();
});
chrome.runtime.onStartup.addListener(schedule);
chrome.storage.onChanged.addListener((ch) => { if (ch.settings) schedule(); });

async function schedule() {
  const { settings = SETTINGS } = await get('settings');
  await chrome.alarms.clear(ALARM);
  if (settings.auto !== true) { await status('Automatic checks are off (Check now still works)'); return; }
  await chrome.alarms.create(ALARM, { periodInMinutes: Math.max(5, Number(settings.poll_minutes) || 17), delayInMinutes: 0.2 });
}
chrome.alarms.onAlarm.addListener((a) => { if (a.name === ALARM) check(false).catch((e) => status(`Check failed: ${e.message}`)); });

function inHours(spec) {
  const [a, b] = spec.split('-');
  const now = new Date().toTimeString().slice(0, 5);
  return a <= b ? now >= a && now < b : now >= a || now < b;
}

async function status(text, extra = {}) {
  await set({ status: { text, at: Date.now(), ...extra } });
}

// ---- reading Field Nation ----------------------------------------------------------------------------------
// The same requests the Field Nation page makes when you open a list, with your Chrome's own login.
// First choice: straight from here. If Chrome doesn't hand this extension your Field Nation login (depends on how
// Field Nation sets its cookie), the requests run inside a Field Nation tab instead: an open one if you have it,
// otherwise a background tab that is closed again straight after.
class LoggedOut extends Error {}

async function direct(path) {
  const r = await fetch(FN + path, { credentials: 'include', headers: { Accept: 'application/json' } });
  if (r.status === 401 || r.status === 403 || !(r.headers.get('content-type') || '').includes('json'))
    throw new LoggedOut('not signed in from the extension');
  if (!r.ok) throw new Error(`Field Nation answered ${r.status} for ${path.split('?')[0]}`);
  return r.json();
}

async function inTab(paths) {
  let tabs = await chrome.tabs.query({ url: FN + '/*', status: 'complete' });
  let made = null;
  if (!tabs.length) {
    made = await chrome.tabs.create({ url: FN + '/robots.txt', active: false });
    for (let i = 0; i < 40; i++) {                     // wait up to 20 s for it to load
      const t = await chrome.tabs.get(made.id);
      if (t.status === 'complete') break;
      await new Promise((r) => setTimeout(r, 500));
    }
    tabs = [made];
  }
  try {
    const [res] = await chrome.scripting.executeScript({
      target: { tabId: tabs[0].id }, world: 'ISOLATED', args: [paths],
      func: async (ps) => Promise.all(ps.map(async (p) => {
        const r = await fetch(p, { credentials: 'include', headers: { Accept: 'application/json' } });
        const ok = r.ok && (r.headers.get('content-type') || '').includes('json');
        return { status: r.status, ok, body: ok ? await r.json() : null };
      }))
    });
    return res.result.map((x, i) => {
      if (x.status === 401 || x.status === 403 || (!x.ok && x.status < 400)) throw new LoggedOut('Field Nation wants you to log in again: open app.fieldnation.com in Chrome');
      if (!x.ok) throw new Error(`Field Nation answered ${x.status} for ${paths[i].split('?')[0]}`);
      return x.body;
    });
  } finally {
    if (made) chrome.tabs.remove(made.id).catch(() => {});
  }
}

// Fetch several paths, remembering which way works on this PC.
async function fnGetAll(paths) {
  const { via = 'direct' } = await get('via');
  if (via === 'direct') {
    try { return await Promise.all(paths.map(direct)); }
    catch (e) { if (!(e instanceof LoggedOut)) throw e; }
  }
  const out = await inTab(paths);
  if (via !== 'tab') await set({ via: 'tab' });
  return out;
}
const listPath = (name) => `/v2/workorders?default_view=list&list=${name}&per_page=100&sticky=1`;

async function check(manual) {
  const { settings = SETTINGS, rules = DEFAULTS, seen = {} } = await get(['settings', 'rules', 'seen']);
  if (!manual && settings.auto !== true) return;                         // switched off: only "Check now"
  if (!manual && !inHours(settings.active_hours)) return status(`Outside active hours (${settings.active_hours})`);

  let avail, routed, assigned;
  try {
    [avail, routed, assigned] = await fnGetAll(
      [listPath('workorders_available'), listPath('workorders_routed'), listPath('workorders_assignments')]);
  } catch (e) {
    if (e instanceof LoggedOut) {
      const { warned } = await get('warned');
      if (!warned) { await notify(`Field Nation assistant: ${e.message}`); await set({ warned: true }); }
    }
    throw e;
  }
  await set({ warned: false });

  const uid = avail.user_id || routed.user_id;
  const orders = [...(routed.results || []).map((w) => ({ w, routed: true })),
                  ...(avail.results || []).map((w) => ({ w, routed: false }))];
  const uniq = [...new Map(orders.map((o) => [o.w.id, o])).values()];
  const fresh = uniq.filter((o) => !seen[o.w.id]);

  let dist = {};
  if (fresh.length && uid) {
    const q = fresh.map((o) => `work_order_id[]=${o.w.id}`).join('&');
    dist = distances((await fnGetAll([`/v2/users/${uid}/distance?${q}`]))[0]);
  }
  const busy = busyFrom(assigned.results);
  const today = new Date().toDateString();
  const log = [];

  for (const { w, routed: isRouted } of fresh) {
    const wo = normalize(w, dist);
    const d = decide(wo, rules, busy);
    const entry = { id: wo.id, title: wo.title, buyer: wo.buyer, miles: wo.miles, routed: isRouted,
                    pay_type: wo.pay_type, ...d, at: Date.now(), sent: false };
    seen[wo.id] = { action: d.action, at: Date.now() };
    log.push(entry);
    if (d.action !== 'skip') {
      const verb = settings.mode === 'live' ? 'Ready to' : 'Would';
      await notify(`${verb} ${d.action.toUpperCase()}${isRouted ? ' (routed to you)' : ''}: ${wo.title}\n` +
                   `${wo.buyer} - ${wo.miles} mi, ${wo.drive_minutes ?? '?'} min drive\n${d.reason}\n` +
                   `${FN}/workorders/${wo.id}`);
    }
  }
  // keep the seen list to the last 30 days
  for (const [id, v] of Object.entries(seen)) if (Date.now() - v.at > 30 * 864e5) delete seen[id];
  const { history = [] } = await get('history');
  await set({ seen, history: [...log.reverse(), ...history].slice(0, 200) });
  const counts = log.reduce((a, e) => ((a[e.action] = (a[e.action] || 0) + 1), a), {});
  await status(`${uniq.length} open, ${fresh.length} new` +
               (fresh.length ? ` (${Object.entries(counts).map(([k, v]) => `${v} ${k}`).join(', ')})` : ''),
               { day: today });
  chrome.action.setBadgeText({ text: log.some((e) => e.action !== 'skip') ? '!' : '' });
  chrome.action.setBadgeBackgroundColor({ color: '#c0f' });
}

// ---- Telegram ------------------------------------------------------------------------------------------------
async function tg(method, body) {
  const { tg_token } = await get('tg_token');
  if (!tg_token) throw new Error('No bot token yet: open Settings & Telegram');
  const r = await fetch(`https://api.telegram.org/bot${tg_token}/${method}`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  const j = await r.json();
  if (!j.ok) throw new Error(`Telegram: ${j.description}`);
  return j.result;
}

async function notify(text) {
  const { tg_chat } = await get('tg_chat');
  if (!tg_chat) return false;
  try { await tg('sendMessage', { chat_id: tg_chat, text: text.slice(0, 3900), disable_web_page_preview: true }); return true; }
  catch (e) { await status(`Telegram failed: ${e.message}`); return false; }
}

// Pairing: the QR code on the settings page opens your bot with a one-time code, so tapping Start sends
// "/start <code>" (typing "/pair <code>" works too). Only a private chat that sent exactly that code is accepted.
async function pair() {
  const { tg_code } = await get('tg_code');
  if (!tg_code) return { ok: false, why: 'No pairing code yet: open Settings & Telegram.' };
  const updates = await tg('getUpdates', { timeout: 0, allowed_updates: ['message'] });
  const hit = updates.reverse().find((u) => u.message && u.message.chat && u.message.chat.type === 'private' &&
                                            ['/start ' + tg_code, '/pair ' + tg_code].includes((u.message.text || '').trim()));
  if (!hit) return { ok: false, waiting: true, why: 'Waiting for you to tap Start in Telegram...' };
  const chat = hit.message.chat;
  await set({ tg_chat: chat.id, tg_name: chat.first_name || chat.username || String(chat.id) });
  await tg('getUpdates', { offset: hit.update_id + 1, timeout: 0 });     // mark read: the code can't be replayed
  await tg('sendMessage', { chat_id: chat.id, text: 'Paired with OCC Field Nation Assistant.' });
  return { ok: true, name: chat.first_name || chat.username };
}

chrome.runtime.onMessage.addListener((m, _sender, reply) => {
  (async () => {
    switch (m.type) {
      case 'check': await check(true); return { ok: true };
      case 'pair': return await pair();
      case 'bot': { const me = await tg('getMe', {}); return { ok: true, bot: me.username }; }
      case 'test': return { ok: await notify('OCC Field Nation Assistant: test notice. Phone alerts are working.') };
      case 'forget-seen': await set({ seen: {}, history: [] }); return { ok: true };
      default: return { ok: false, why: 'unknown request' };
    }
  })().then(reply, (e) => reply({ ok: false, why: String(e.message || e) }));
  return true;
});
