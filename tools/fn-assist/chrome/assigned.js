// assigned.js - looks after work you already have. For each assigned work order (Field Nation's own
// /v2/workorders/<id> and /v2/workorders/<id>/messages answers) it lists what needs you, most urgent first:
//   hold      an unacknowledged hold                       -> acknowledge it
//   reply     the newest message is from the buyer          -> read it / answer
//   waiting   you asked a question, no answer in 2 days     -> follow up
//   late      past the start time, not checked in           -> check in, or ask for a new time
//   window    the agreed window has ended, work not done    -> ask for a schedule update
//   confirm   starts soon and is not confirmed              -> confirm (the Confirm button is yours to press)
//   return    parts to send back, no return shipment logged -> log the shipment with its tracking number
//   notes     checked out, closeout notes empty             -> write them
//   tasks     checked out, tasks still open                 -> finish them
//   submit    checked out a while ago, not submitted        -> Submit For Review (yours to press)
// It never presses anything in Field Nation: every item is a suggestion with a link.
// Pure: no network, no browser. test_assigned.mjs checks it with shapes seen on the live site (Dec 2026).

export const ASSIGNED_DEFAULTS = {
  confirm_hours: 72,        // flag an unconfirmed job this long before it starts
  late_minutes: 15,         // flag a job not checked in this long after its start
  closeout_hours: 24,       // flag a checked-out job not submitted after this long
  reply_minutes: 0,
  nudge_hours: 48,          // you asked a question and the buyer hasn't answered in this long         // tell me about a buyer's message after this long (0 = right away)
  digest_time: '07:00'      // one summary a day, at the first check after this time
};

const H = 3600e3;
const utc = (s) => (s ? new Date(String(s).replace(' ', 'T') + 'Z') : null);
const ENT = { '&amp;': '&', '&lt;': '<', '&gt;': '>', '&quot;': '"', '&#039;': "'", '&#39;': "'", '&nbsp;': ' ' };
export const plain = (s) => String(s ?? '').replace(/<[^>]+>/g, ' ').replace(/&(amp|lt|gt|quot|#0?39|nbsp);/g, (m) => ENT[m] || m)
  .replace(/\s+/g, ' ').trim();
const when = (x) => (x && x.local && x.local.date ? `${x.local.date} ${String(x.local.time || '').slice(0, 5)}`.trim() : '');
const ago = (ms) => (ms < H ? `${Math.max(1, Math.round(ms / 60e3))} min` : ms < 48 * H ? `${Math.round(ms / H)} h` : `${Math.round(ms / 24 / H)} days`);

// Field Nation's own wording for return work: "Bring Old Modem to FedEx", "return the defective unit", "RMA ...".
const RETURN_WORDS = /\b(rma|return(ed|ing)?\s+(the\s+)?(old|defective|failed|bad|faulty|replaced)|ship\s+(it\s+)?back|bring\s+(the\s+)?old\b[^.]{0,40}\b(fedex|ups|usps|dhl)|return\s+label|prepaid\s+label)/i;

export function flatMessages(answer) {
  const out = [];
  for (const m of (answer && answer.results) || []) { out.push(m); for (const r of m.replies || []) out.push(r); }
  return out.filter((m) => m && m.created && m.created.utc).sort((a, b) => (a.created.utc < b.created.utc ? -1 : 1));
}

// Field Nation's own notices ("This work order is on hold ...", "... has resolved this problem ...") come in as
// messages too; the ones about holds are covered by the hold check, the rest still count as news.
const AUTO_HOLD = /^this work order is on hold\b/i;
// "Thank you!", "Sounds good", "Got it." need no answer.
const PLEASANTRY = /^(ok(ay)?|k|thanks?( you)?( so much| very much)?|thank you[\w ,]{0,20}|ty|great|perfect|awesome|sounds good|got it|will do|noted|you too|appreciate it|np|no problem)[\s!.,:)-]*$/i;

export function review(w, msgAnswer, uid, now = new Date(), cfg = {}) {
  const c = { ...ASSIGNED_DEFAULTS, ...cfg };
  const st = w.status || {};
  const code = st.code || '', display = st.display || st.name || '';
  const sw = (w.schedule || {}).service_window || {};
  const start = utc((sw.start || {}).utc), end = utc((sw.end || {}).utc);
  const holds = ((w.holds || {}).results || []);
  const onHold = holds.length > 0 || /hold/i.test(display);
  const checkedOut = code === 'checked_out';
  const checkedIn = code === 'checked_in' || /checked in|on site|working/i.test(display);
  const tasks = ((w.tasks || {}).results || []);
  const open = tasks.filter((t) => t.status && t.status !== 'complete' && !t.completed);
  const typeOf = (t) => (t.type && (t.type.key || t.type.name)) || '';
  const items = [];
  const add = (kind, level, text, extra = {}) => items.push({ kind, level, text, key: `${w.id}:${kind}:${extra.mark || ''}`, ...extra });

  // holds
  for (const h of holds) {
    const ack = (h.acknowledgment || {}).status === 'acknowledged';
    const why = [h.type && h.type.name, h.reason].filter(Boolean).join(': ');
    if (!ack) add('hold', 'now', `On hold (${why}) and not acknowledged yet`, { next: 'Open it and press Acknowledge', mark: h.id });
  }

  // messages: the newest one that isn't yours
  const msgs = flatMessages(msgAnswer);
  const last = msgs[msgs.length - 1];
  const lastText = last ? plain(last.message) : '';
  if (last && last.from && uid && last.from.id !== uid && !AUTO_HOLD.test(lastText) && !PLEASANTRY.test(lastText)) {
    const t = utc(last.created.utc);
    if (now - t >= c.reply_minutes * 60e3) {
      const old = now - t > 24 * H;
      add('reply', old ? 'now' : 'today', `${old ? 'Unanswered ' + ago(now - t) + ': ' : 'New message: '}${last.from.name || 'buyer'}: "${plain(last.message).slice(0, 220)}"`,
          { next: 'Read it and answer if it needs one', mark: last.created.utc });
    }
  }

  // you asked, they haven't answered
  if (last && last.from && uid && last.from.id === uid && /\?/.test(lastText) && !onHold) {
    const t = utc(last.created.utc);
    if (now - t > c.nudge_hours * H)
      add('waiting', 'today', `No answer for ${ago(now - t)} to your question: "${lastText.slice(0, 120)}"`,
          { next: 'Follow up, or call the contact', mark: last.created.utc });
  }

  if (!onHold && start) {
    const done = checkedOut || st.id >= 4;
    const exact = sw.mode !== 'between';
    if (!done && !checkedIn && exact && now - start > c.late_minutes * 60e3 && now - start < 3 * 24 * H)
      add('late', 'now', `Start time ${when(sw.start)} has passed and you're not checked in`,
          { next: 'Check in, or message the buyer and ask for a new time', mark: sw.start.utc });
    if (!done && !checkedIn && !exact && end && now > end)
      add('window', 'now', `The window ${when(sw.start)} to ${when(sw.end)} has ended without a visit`,
          { next: 'Request a schedule update', mark: sw.end.utc });
    if (st.confirmed === false && start > now && start - now <= c.confirm_hours * H)
      add('confirm', 'today', `Not confirmed yet; starts ${when(sw.start)}`, { next: 'Open it and press Confirm', mark: sw.start.utc });
  }

  // parts that go back
  const desc = typeof w.description === 'string' ? w.description : ((w.description || {}).description || '');
  const text = `${w.title || ''} ${plain(desc)}`;
  const back = ((w.shipments || {}).results || []).filter((s) => /from\s*site|return|outgoing/i.test(s.direction || ''));
  const tracked = back.some((s) => s.carrier && (s.carrier.tracking || '').trim());
  if (RETURN_WORDS.test(text) && !tracked && (checkedOut || checkedIn))
    add('return', checkedOut ? 'today' : 'info', 'Parts go back on this one and no return shipment is logged',
        { next: 'Shipments -> Add Shipment -> Ship from site, with the tracking number; upload the drop-off receipt' });

  if (checkedOut) {
    const logs = ((w.time_logs || {}).results || []);
    const outs = logs.map((l) => utc(((l.out || {}).created || {}).utc)).filter(Boolean).sort((a, b) => a - b);
    const lastOut = outs[outs.length - 1];
    if (!plain(w.closing_notes)) add('notes', 'today', 'Checked out but the closeout notes are empty', { next: 'Write the closeout notes' });
    const left = open.filter((t) => !['checkin', 'checkout'].includes(typeOf(t)));
    if (left.length) add('tasks', 'today', `Open tasks: ${left.map((t) => plain(t.label || t.description)).slice(0, 4).join('; ')}`,
                         { next: 'Finish them before submitting' });
    const inProgress = /^\s*status:\s*in progress/i.test(plain(w.closing_notes));     // your own marker for "coming back"
    if (lastOut && now - lastOut > c.closeout_hours * H && !inProgress)
      add('submit', items.some((i) => ['notes', 'tasks', 'return'].includes(i.kind)) ? 'today' : 'now',
          `Checked out ${ago(now - lastOut)} ago and not submitted`,
          { next: (w.actions || []).includes('complete') && !left.length ? 'Ready: Submit For Review (yours to press)' : 'Finish what is listed, then Submit For Review',
            mark: Math.floor((now - lastOut) / (24 * H)) });
  }

  const rank = { now: 0, today: 1, info: 2 };
  items.sort((a, b) => rank[a.level] - rank[b.level]);
  return { id: w.id, title: plain(w.title), buyer: (w.company || {}).name || '', status: display,
           start: when(sw.start), end: sw.mode === 'between' ? when(sw.end) : '', on_hold: onHold, items };
}

// One message for the phone: what needs you, then today's and tomorrow's work.
export function digest(reviews, now = new Date()) {
  const pad = (n) => String(n).padStart(2, '0');
  const local = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  const today = local(now), tomorrow = local(new Date(+now + 24 * H));
  const todo = reviews.flatMap((r) => r.items.filter((i) => i.level !== 'info').map((i) => `- #${r.id} ${r.buyer}: ${i.text}. ${i.next || ''}`.trim()));
  const sched = (d) => reviews.filter((r) => !r.on_hold && r.start.startsWith(d))
    .sort((a, b) => (a.start < b.start ? -1 : 1)).map((r) => `- ${r.start.slice(11)} #${r.id} ${r.buyer}: ${r.title.slice(0, 60)}${/confirm/i.test(r.status) ? '' : ` (${r.status})`}`);
  const held = reviews.filter((r) => r.on_hold).map((r) => `#${r.id}`);
  const parts = [`Field Nation: ${reviews.length} assigned`];
  parts.push(todo.length ? `NEEDS YOU (${todo.length})\n${todo.join('\n')}` : 'Nothing needs you right now.');
  const t = sched(today), m = sched(tomorrow);
  if (t.length) parts.push(`TODAY\n${t.join('\n')}`);
  if (m.length) parts.push(`TOMORROW\n${m.join('\n')}`);
  if (held.length) parts.push(`On hold: ${held.join(', ')}`);
  return parts.join('\n\n');
}
