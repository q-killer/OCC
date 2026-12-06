const $ = (id) => document.getElementById(id);
const esc = (s) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

async function refresh() {
  const s = await chrome.storage.local.get(['status', 'history', 'settings', 'tg_chat', 'tg_name']);
  const st = s.settings || {};
  $('state').innerHTML = `Mode <b>${esc(st.mode || 'dry')}</b> · every ${esc(st.poll_minutes || 17)} min · ${esc(st.active_hours || '')}` +
    ` · phone: ${s.tg_chat ? `<span class="ok">${esc(s.tg_name)}</span>` : '<span class="bad">not set up</span>'}`;
  $('status').textContent = s.status ? `${new Date(s.status.at).toLocaleTimeString()}  ${s.status.text}` : 'Waiting for the first check…';
  const h = (s.history || []).slice(0, 15);
  if (h.length) $('list').innerHTML = h.map((e) =>
    `<div class="item ${esc(e.action)}"><b>${esc(e.action.toUpperCase())}</b> ${e.routed ? '(routed) ' : ''}` +
    `<a href="https://app.fieldnation.com/workorders/${Number(e.id)}" target="_blank">#${Number(e.id)}</a> ${esc(e.title)}<br>` +
    `${esc(e.buyer)} · ${esc(e.miles)} mi · ${esc(e.reason)}</div>`).join('');
  chrome.action.setBadgeText({ text: '' });
}

$('check').onclick = async () => {
  $('status').textContent = 'Checking…';
  const r = await chrome.runtime.sendMessage({ type: 'check' });
  if (!r.ok) $('status').innerHTML = `<span class="bad">${esc(r.why)}</span>`; else refresh();
};
$('opts').onclick = () => chrome.runtime.openOptionsPage();
chrome.storage.onChanged.addListener(refresh);
refresh();
