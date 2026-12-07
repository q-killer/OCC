const $ = (id) => document.getElementById(id);
const esc = (s) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

async function refresh() {
  const s = await chrome.storage.local.get(['status', 'history', 'settings', 'tg_chat', 'tg_name', 'assigned']);
  const st = s.settings || {};
  const on = st.auto === true;
  $('auto').textContent = on ? 'Stop automatic checks' : 'Start automatic checks';
  $('state').innerHTML = (on ? `Automatic: every ${esc(st.poll_minutes || 17)} min · ${esc(st.active_hours || '')}` : '<span class="bad">Automatic checks off</span>') +
    ` · mode <b>${esc(st.mode || 'dry')}</b>` +
    ` · phone: ${s.tg_chat ? `<span class="ok">${esc(s.tg_name)}</span>` : '<span class="bad">not set up</span>'}`;
  $('status').textContent = s.status ? `${new Date(s.status.at).toLocaleTimeString()}  ${s.status.text}` : 'Waiting for the first check…';
  const h = (s.history || []).slice(0, 15);
  if (h.length) $('list').innerHTML = h.map((e) =>
    `<div class="item ${esc(e.action)}"><b>${esc(e.action.toUpperCase())}</b> ${e.routed ? '(routed) ' : ''}` +
    `<a href="https://app.fieldnation.com/workorders/${Number(e.id)}" target="_blank">#${Number(e.id)}</a> ${esc(e.title)}<br>` +
    `${esc(e.buyer)} · ${esc(e.miles)} mi · ${esc(e.reason)}</div>`).join('');
  const rv = (s.assigned && s.assigned.reviews) || [];
  const items = rv.flatMap((r) => r.items.map((i) => ({ r, i })));
  if (s.assigned) $('needs').innerHTML = items.length ? items.map(({ r, i }) =>
    `<div class="item ${esc(i.level)}"><a href="https://app.fieldnation.com/workorders/${Number(r.id)}" target="_blank">#${Number(r.id)}</a> ` +
    `${esc(r.buyer)}: ${esc(i.text)}<br><span class="note">-> ${esc(i.next || 'Open it')}</span></div>`).join('')
    : `All ${rv.length} assigned work orders are in order.`;
}

$('check').onclick = async () => {
  $('status').textContent = 'Checking…';
  const r = await chrome.runtime.sendMessage({ type: 'check' });
  if (!r.ok) $('status').innerHTML = `<span class="bad">${esc(r.why)}</span>`; else refresh();
};
$('auto').onclick = async () => {
  const { settings = {} } = await chrome.storage.local.get('settings');
  await chrome.storage.local.set({ settings: { ...settings, auto: settings.auto !== true } });   // background re-schedules on change
};
$('summary').onclick = async () => {
  $('status').textContent = 'Sending summary…';
  const r = await chrome.runtime.sendMessage({ type: 'summary' });
  $('status').innerHTML = r.ok ? '<span class="ok">Summary sent.</span>' : `<span class="bad">${esc(r.why)}</span>`;
  if (r.ok) refresh();
};
$('opts').onclick = () => chrome.runtime.openOptionsPage();
chrome.storage.onChanged.addListener(refresh);
refresh();
