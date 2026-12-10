// test_normalize.mjs - Field Nation data as seen on the live site, through normalize + rules. Run: node test_normalize.mjs
import { normalize, distances, busyFrom } from './normalize.js';
import { decide } from './rules.js';

const W = (id, type, base, add, hours, start) => ({ id, title: `WO ${id}`, company: { name: 'Buyer' },
  pay: { type, base: { units: base[0], amount: base[1] }, additional: { units: add[0], amount: add[1] }, hours,
         expenses: { sum: { all: 0 } } },
  schedule: { service_window: { mode: 'exact', start: { utc: start }, end: { utc: '' } } } });

const dist = distances([
  { work_order_id: 1, crow: { miles: 16 }, driving: { miles: 19, time: 1815 } },
  { work_order_id: 2, crow: { miles: 6 }, driving: { miles: 8, time: 987 } },
  { work_order_id: 3, crow: { miles: 10 }, driving: { miles: 12, time: 1200 } },
  { work_order_id: 4, crow: { miles: 10 }, driving: { miles: 12, time: 1200 } },
  { work_order_id: 5, crow: { miles: 5 }, driving: { miles: 6, time: 700 } },
  { work_order_id: 6, crow: { miles: 22 }, driving: { miles: 27, time: 2400 } }]);

let fails = 0;
function check(name, w, action, expect = {}) {
  const n = normalize(w, dist);
  const d = decide(n, {}, []);
  const ok = d.action === action && Object.entries(expect).every(([k, v]) => (k in d.offer ? d.offer[k] : d[k]) === v);
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}: ${n.pay_type} ${n.miles} mi -> ${d.action} - ${d.reason}`);
  fails += !ok;
}
const S = '2026-12-10 15:30:00';
check('fixed $690 est 8 h, 19 mi covers $520 + $68', W(1, 'fixed', [1, 690], [0, 0], 8, S), 'request');
check('hourly $65 x 2 h, 8 mi: at $65/h, request as posted', W(2, 'hourly', [2, 65], [0, 0], 0, S), 'request');
check('hourly $75 x 6 h covers $390 + $55', W(3, 'hourly', [6, 75], [0, 0], 4, S), 'request');
check('blended $95/1.5 h + 2 h @ $65', W(4, 'blended', [1.5, 95], [2, 65], 0, S), 'counter', { first_amount: 228, first_hours: 3.5, total_min: 283 });   // never under the $225 posted
check('blended $85/2 h + 1 h @ $40 = $41.67/h', W(5, 'blended', [2, 85], [1, 40], 0, S), 'skip');
check('27 driving miles is past 22', W(6, 'fixed', [1, 900], [0, 0], 4, S), 'skip');
check('device 2 x $85 est 4 h = $42.50/h', W(2, 'device', [2, 85], [0, 0], 4, S), 'skip');

const busy = busyFrom([W(9, 'fixed', [1, 250], [0, 0], 4, '2026-12-10 15:00:00')]);
const n = normalize(W(2, 'hourly', [3, 80], [0, 0], 0, '2026-12-10 17:00:00'), dist);
const d = decide(n, {}, busy);
console.log(`${d.action === 'skip' ? 'ok  ' : 'FAIL'} overlaps a 4 h assigned job: ${d.reason}`); fails += d.action !== 'skip';
console.log(fails ? `${fails} FAILED` : 'all normalize checks ok');
process.exit(fails ? 1 : 0);
