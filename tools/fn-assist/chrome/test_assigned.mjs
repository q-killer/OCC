// test_assigned.mjs - the assigned-work checks, against shapes read from the live site on 2026-12-07.
// Run: node test_assigned.mjs
import { review, digest, flatMessages, plain } from './assigned.js';

const ME = 754087;
const NOW = new Date('2026-12-07T15:10:00Z');                 // Mon 12/7 9:10 AM Central
const at = (utc, local) => ({ utc, local: { date: local.slice(0, 10), time: local.slice(11) } });
const win = (mode, s, sl, e, el) => ({ service_window: { mode, start: at(s, sl), end: e ? at(e, el) : { utc: '', local: { date: '', time: '' } } } });
const status = (display, code, confirmed, id = 3) => ({ id, name: 'Assigned', display, code, confirmed });
const task = (label, key, st = 'incomplete') => ({ label, type: { key }, status: st });
const msg = (fromId, name, utc, text, replies = []) => ({ from: { id: fromId, name }, created: { utc }, message: text, replies });
const msgs = (...m) => ({ results: m });
const out = (utc) => ({ out: { created: { utc } } });

let fails = 0;
function expect(name, r, kinds) {
  const got = r.items.map((i) => i.kind).sort().join(',');
  const want = [...kinds].sort().join(',');
  const ok = got === want;
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}: [${got}]${ok ? '' : ` want [${want}]`}`);
  if (!ok) for (const i of r.items) console.log(`       ${i.level} ${i.kind}: ${i.text}`);
  fails += !ok;
  return r;
}

// LTCG 46029: on hold, hold acknowledged, last message is your acknowledgement -> nothing to do
expect('acknowledged hold', review({ id: 20407419, title: '46029 Safe Programming', status: status('On hold', 'on_schedule', false),
  schedule: win('exact', '2026-12-01 15:30:00', '2026-12-01 09:30:00'),
  holds: { results: [{ id: 24, acknowledgment: { status: 'acknowledged' }, type: { name: 'Pending Reschedule' }, reason: 'Customer put on HOLD' }] },
  tasks: { results: [task('Check in', 'checkin'), task('Enter close out notes', 'closeoutnotes')] } },
  msgs(msg(425362, 'Field Nation', '2026-11-24 21:00:43', 'This work order is on hold. Reason: Pending Reschedule.'),
       msg(ME, 'Jon', '2026-11-24 21:32:53', 'I have confirmed that I understand this workorder is on hold')), ME, NOW), []);

// same, hold not acknowledged
expect('new hold', review({ id: 1, status: status('On hold', 'on_schedule', false), schedule: win('exact', '2026-12-09 15:30:00', '2026-12-09 09:30:00'),
  holds: { results: [{ id: 24, acknowledgment: null, type: { name: 'Pending Reschedule' }, reason: 'Site pushed out' }] } },
  msgs(msg(425362, 'Field Nation', '2026-12-07 14:00:00', 'This work order is on hold. Reason: Pending Reschedule.')), ME, NOW), ['hold']);

// Maxim BIOS 20446719: buyer answered this morning (denied the reschedule), unconfirmed, starts Wed 10:00
const bios = expect('buyer reply + confirm', review({ id: 20446719, title: 'Self-Checkout POS BIOS Upgrade', company: { name: 'Maxim Technologies' },
  status: status('Start Time Set', 'on_schedule', false), schedule: win('hours', '2026-12-09 16:00:00', '2026-12-09 10:00:00', '2026-12-09 17:00:00', '2026-12-09 11:00:00'),
  tasks: { results: [task('Check in', 'checkin')] } },
  msgs(msg(ME, 'Jon Hinman', '2026-12-07 13:55:18', 'Any adjustments here? '),
       msg(892775, 'Jeremiah Harmon', '2026-12-07 14:40:10', 'Jeremiah Harmon has resolved this problem and denied the proposed schedule.\nDeny reason: provider confirmed original start time as scheduled.')),
  ME, NOW), ['reply', 'confirm']);
if (!/denied the proposed schedule/.test(bios.items[0].text)) { console.log('FAIL reply text'); fails++; }

// Walmart 20388973: unconfirmed, starts 12/10 09:00 = 72 h away -> confirm; the buyer's "Thank you!" needs no answer
expect('walmart', review({ id: 20388973, status: status('Start Time Set', 'on_schedule', false),
  schedule: win('hours', '2026-12-10 15:00:00', '2026-12-10 09:00:00', '2026-12-11 01:00:00', '2026-12-10 19:00:00') },
  msgs(msg(ME, 'Jon', '2026-11-18 15:26:39', 'Thank you, Jessica.'), msg(1040270, 'Jessica', '2026-11-18 18:46:25', 'Thank you!')), ME, NOW), ['confirm']);
// a real question from the buyer a week ago is still flagged, as urgent
expect('old question', review({ id: 2, status: status('Confirmed', 'on_schedule', true), schedule: win('exact', '2026-12-20 15:00:00', '2026-12-20 09:00:00') },
  msgs(msg(77, 'Dana', '2026-11-30 15:00:00', 'Can you bring a 10 ft ladder?')), ME, NOW), ['reply']);
// ECI-style: your question with no answer; at 44 h nothing yet, at 3 days follow up
const eci = { id: 20316116, status: status('Confirmed', 'on_schedule', true), schedule: win('exact', '2026-12-16 15:00:00', '2026-12-16 09:00:00') };
const eciM = msgs(msg(ME, 'Jon', '2026-12-05 19:07:19', 'Alex, I can start Wednesday 12/16 at 9. Does that work?'));
expect('waiting 44 h', review(eci, eciM, ME, NOW), []);
expect('waiting 3 days', review(eci, eciM, ME, new Date('2026-12-08T20:00:00Z')), ['waiting']);

// LTCG 43618: confirmed for tomorrow, no messages -> nothing
expect('confirmed tomorrow', review({ id: 20423211, status: status('Confirmed', 'on_schedule', true),
  schedule: win('exact', '2026-12-08 15:30:00', '2026-12-08 09:30:00') }, msgs(), ME, NOW), []);

// Scarsdale 20418037: "On my way" for 9:00 -> 10 minutes in, not late yet; at 9:20 it is
const sc = { id: 20418037, status: status('On my way', 'on_schedule', true), schedule: win('hours', '2026-12-07 15:00:00', '2026-12-07 09:00:00', '2026-12-07 15:45:00', '2026-12-07 09:45:00') };
expect('on my way, 10 min', review(sc, msgs(), ME, NOW), []);
expect('20 min, not checked in', review(sc, msgs(), ME, new Date('2026-12-07T15:20:00Z')), ['late']);

// EarthCam 20335283: checked out 12/1, notes say "STATUS: In progress" (coming back) -> no submit nag
expect('in progress, coming back', review({ id: 20335283, status: status('Checked out', 'checked_out', true),
  schedule: win('between', '2026-12-03 20:00:00', '2026-12-03 14:00:00', '2026-12-03 20:45:00', '2026-12-03 14:45:00'),
  closing_notes: 'STATUS: In progress - footage transfer still running; return visit planned.', actions: ['complete'],
  time_logs: { results: [out('2026-12-01 22:00:00')] } },
  msgs(msg(1040058, 'Sharon Duffy', '2026-12-03 21:55:09', 'Hi Jon.'), msg(ME, 'Jon', '2026-12-05 18:41:18', 'Hi Sharon, quick update')), ME, NOW), []);

// Maxim 20422335: checked out 12/2, notes written, everything done -> ready to submit
const mx = expect('ready to submit', review({ id: 20422335, status: status('Checked out', 'checked_out', true),
  schedule: win('between', '2026-12-02 18:00:00', '2026-12-02 12:00:00', '2026-12-07 17:00:00', '2026-12-07 11:00:00'),
  closing_notes: 'Camera 25 signal restored, pilot form submitted.', actions: ['closing_notes', 'complete'],
  tasks: { results: [task('Check out', 'checkout', 'complete')] }, time_logs: { results: [out('2026-12-02 20:00:00')] } },
  msgs(msg(892775, 'Jeremiah', '2026-12-04 19:42:44', 'still need the report'), msg(ME, 'Jon', '2026-12-05 18:59:04', 'the closeout report is submitted')), ME, NOW), ['submit']);
if (!/^Ready/.test(mx.items[0].next)) { console.log('FAIL submit next: ' + mx.items[0].next); fails++; }

// EarthCam 19695117 as it was this morning: return job, checked out in August, no return shipment -> return + submit
const ec = { id: 19695117, title: 'Order WS0803264688 - Service Call - Replace Modem - Pick Up from FedEx & Bring Old Modem to FedEx',
  status: status('Checked out', 'checked_out', true), schedule: win('exact', '2026-08-06 19:00:00', '2026-08-06 14:00:00'),
  closing_notes: 'Arrived on site ...', actions: ['complete'], time_logs: { results: [out('2026-08-06 22:21:08')] }, shipments: { results: [] } };
expect('return not logged', review(ec, msgs(), ME, NOW), ['return', 'submit']);
// ... and after logging FedEx 876303868013 from site
expect('return logged', review({ ...ec, shipments: { results: [{ direction: 'from site', status: 'New',
  carrier: { name: 'fedex', tracking: '876303868013' } }] } }, msgs(), ME, NOW), ['submit']);

// checked out yesterday, notes empty, a photo task open -> notes + tasks, and not yet 24 h
expect('notes and tasks', review({ id: 5, status: status('Checked out', 'checked_out', true), schedule: win('exact', '2026-12-06 15:00:00', '2026-12-06 09:00:00'),
  closing_notes: '', tasks: { results: [task('Upload photo of completed work', 'picture'), task('Check out', 'checkout')] },
  time_logs: { results: [out('2026-12-06 20:00:00')] } }, msgs(), ME, NOW), ['notes', 'tasks']);

// a 'between' window that ended with no visit (ECI-style, before the visit)
expect('window ended', review({ id: 6, status: status('Confirmed', 'on_schedule', true),
  schedule: win('between', '2026-11-09 14:00:00', '2026-11-09 08:00:00', '2026-11-21 05:00:00', '2026-11-20 23:00:00') }, msgs(), ME, NOW), ['window']);

// replies nested under a thread are found; entities decoded
const flat = flatMessages(msgs(msg(ME, 'Jon', '2026-12-01 10:00:00', 'a', [msg(9, 'B', '2026-12-06 10:00:00', 'I&#039;ll call &amp; check')])));
if (flat.length !== 2 || plain(flat[1].message) !== "I'll call & check") { console.log('FAIL nested replies / entities'); fails++; } else console.log('ok   nested replies, entities');

// keys stay the same between checks (so the phone hears about each thing once) and change when it moves on
const k1 = review({ ...sc }, msgs(), ME, new Date('2026-12-07T15:20:00Z')).items[0].key;
const k2 = review({ ...sc }, msgs(), ME, new Date('2026-12-07T15:37:00Z')).items[0].key;
if (k1 !== k2) { console.log('FAIL stable keys'); fails++; } else console.log('ok   stable keys');

const d = digest([bios, review(sc, msgs(), ME, NOW), review({ id: 20423211, title: '43618 Safe Programming', company: { name: 'LTCG' },
  status: status('Confirmed', 'on_schedule', true), schedule: win('exact', '2026-12-08 15:30:00', '2026-12-08 09:30:00') }, msgs(), ME, NOW)], NOW);
const dok = /NEEDS YOU \(2\)/.test(d) && /TODAY\n- 09:00 #20418037/.test(d) && /TOMORROW\n- 09:30 #20423211 LTCG: 43618/.test(d);
console.log(`${dok ? 'ok  ' : 'FAIL'} digest`); if (!dok) { console.log(d); fails++; }

console.log(fails ? `${fails} FAILED` : 'all assigned checks ok');
process.exit(fails ? 1 : 0);
