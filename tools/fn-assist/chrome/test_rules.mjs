// test_rules.mjs - the rules give the answers their owner would give. Run: node test_rules.mjs
import { decide, dispatchCharge, DEFAULTS } from './rules.js';

const T = new Date(2026, 11, 8, 9, 0);
let fails = 0;
function check(name, wo, action, busy, expect = {}) {
  const d = decide({ start: T, ...wo }, {}, busy || []);
  const ok = d.action === action && Object.entries(expect).every(([k, v]) => (k in d.offer ? d.offer[k] : d[k]) === v);
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}: ${d.action} - ${d.reason} ${Object.keys(d.offer).length ? JSON.stringify(d.offer) : ''}`);
  fails += !ok;
}
const eq = (a, b) => { if (a !== b) { console.log(`FAIL travel ${a} != ${b}`); fails++; } };
eq(dispatchCharge(10, DEFAULTS), 55); eq(dispatchCharge(12.5, DEFAULTS), 55);
eq(dispatchCharge(20, DEFAULTS), 70); eq(dispatchCharge(22, DEFAULTS), 74);

check('too far', { pay_type: 'hourly', amount: 90, hours: 3, miles: 23 }, 'skip');
check('no distance', { pay_type: 'hourly', amount: 90, hours: 3 }, 'skip');
check('fixed $100 / 1.5 h', { pay_type: 'fixed', amount: 100, hours: 1.5, miles: 5 }, 'skip', null, { effective_rate: 50 });
check('hourly $60 x 1 h', { pay_type: 'hourly', amount: 60, hours: 1, miles: 5 }, 'skip', null, { effective_rate: 30 });
check('fixed $125 / 2 h', { pay_type: 'fixed', amount: 125, hours: 2, miles: 8 }, 'counter', null,
      { first_hours: 2, first_amount: 130, extra_rate: 65, dispatch: 55, total_min: 185 });
check('hourly $60 x 4 h', { pay_type: 'hourly', amount: 60, hours: 4, miles: 18 }, 'counter', null,
      { first_hours: 4, first_amount: 260, dispatch: 66, total_min: 326 });
// The bug of 2026-12-09: a fixed price under $65/h got $130 for 2 h, less than the posting.
check('fixed $250 / 4 h: never under $250', { pay_type: 'fixed', amount: 250, hours: 4, miles: 8 }, 'counter', null,
      { first_hours: 4, first_amount: 260, extra_rate: 65, total_min: 315 });
check('fixed $370 / 6 h', { pay_type: 'fixed', amount: 370, hours: 6, miles: 8 }, 'counter', null,
      { first_amount: 390, total_min: 445 });
check('blended, posted extra $70 kept', { pay_type: 'blended', amount: 100, first_hours: 2, extra_rate: 70, hours: 2, miles: 5 },
      'skip', null, { effective_rate: 50 });
check('blended $110 + $70/h, 3 h', { pay_type: 'blended', amount: 110, first_hours: 2, extra_rate: 70, hours: 3, miles: 5 },
      'counter', null, { first_amount: 195, extra_rate: 70 });
// The owner's rule: $65/h or more is requested as posted, even if dispatch isn't paid.
check('$70/h travel paid', { pay_type: 'hourly', amount: 70, hours: 3, miles: 10, travel_paid: 60 }, 'request');
check('$70/h x 3 h, 20 mi, no travel', { pay_type: 'hourly', amount: 70, hours: 3, miles: 20 }, 'request');
check('exactly $65/h', { pay_type: 'fixed', amount: 130, hours: 2, miles: 20 }, 'request');
check('$64.99/h', { pay_type: 'fixed', amount: 129.98, hours: 2, miles: 5 }, 'counter', null, { first_amount: 130 });
check('blended at target', { pay_type: 'blended', amount: 130, first_hours: 2, extra_rate: 65, hours: 3, miles: 6 }, 'request');
check('per device $20 x 4', { pay_type: 'per_device', amount: 20, devices: 4, miles: 3 }, 'skip', null, { effective_rate: 40 });
check('unknown pay', { pay_type: 'mystery', amount: 500, miles: 3 }, 'skip');
check('overlaps assigned', { pay_type: 'hourly', amount: 80, hours: 2, miles: 4 }, 'skip',
      [[new Date(2026, 11, 8, 11, 30), new Date(2026, 11, 8, 13, 0)]]);
check('clear of assigned', { pay_type: 'hourly', amount: 80, hours: 2, miles: 4, travel_paid: 55 }, 'request',
      [[new Date(2026, 11, 8, 13, 0), new Date(2026, 11, 8, 14, 0)]]);
// The promises: only jobs under $65/h are countered; a counter never asks less than the posting, in total or per
// hour after the first block, and never under $185 ($130 for the first 2 h + $55 dispatch).
let worst = Infinity, n = 0, bad = 0;
for (const pay_type of ['fixed', 'hourly', 'blended', 'per_device'])
  for (let amount = 20; amount <= 900; amount += 7)
    for (const hours of [0.5, 1, 1.5, 2, 3, 4, 8, null])
      for (const extra_rate of [50, 80])
        for (const miles of [1, 9, 12.5, 15, 22]) {
          const d = decide({ pay_type, amount, hours, miles, first_hours: 1, extra_rate, devices: 3, start: T });
          if (d.action !== 'counter') continue;
          n++;
          const h = Math.max(hours || 2, 2);
          const posted = pay_type === 'fixed' ? amount : pay_type === 'hourly' ? amount * h
                       : pay_type === 'blended' ? amount + extra_rate * Math.max(0, h - 1) : amount * 3;
          const o = d.offer;
          const wrong = d.effective_rate >= 65 || o.first_amount < posted || o.first_amount + o.dispatch !== o.total_min
                     || (pay_type === 'blended' && o.extra_rate < extra_rate) || (pay_type === 'hourly' && o.extra_rate < amount);
          if (wrong && bad++ < 5) console.log('FAIL counter under the posting:', JSON.stringify({ pay_type, amount, hours, extra_rate, posted, o }));
          worst = Math.min(worst, o.total_min);
        }
console.log(`${bad || worst < 185 ? 'FAIL' : 'ok  '} ${n} counters: none under the posting or $65/h+, the least is $${worst}`);
fails += bad + (worst < 185);
console.log(fails ? `${fails} FAILED` : 'all rules ok');
process.exit(fails ? 1 : 0);
