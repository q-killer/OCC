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
      { first_amount: 130, extra_rate: 65, dispatch: 55 });
check('hourly $60 x 4 h', { pay_type: 'hourly', amount: 60, hours: 4, miles: 18 }, 'counter', null,
      { max_hours: 4, dispatch: 66, total_if_max: 326 });
check('$70/h travel paid', { pay_type: 'hourly', amount: 70, hours: 3, miles: 10, travel_paid: 60 }, 'request');
check('$70/h x 3 h, 20 mi: $210 < $195 + $70', { pay_type: 'hourly', amount: 70, hours: 3, miles: 20 }, 'counter', null,
      { keep_pay: true, dispatch: 70 });
check('$90/h x 4 h, 20 mi: $360 >= $260 + $70', { pay_type: 'hourly', amount: 90, hours: 4, miles: 20 }, 'request');
check('blended at target', { pay_type: 'blended', amount: 130, first_hours: 2, extra_rate: 65, hours: 3, miles: 6 },
      'counter', null, { keep_pay: true, dispatch: 55 });
check('per device $20 x 4', { pay_type: 'per_device', amount: 20, devices: 4, miles: 3 }, 'skip', null, { effective_rate: 40 });
check('unknown pay', { pay_type: 'mystery', amount: 500, miles: 3 }, 'skip');
check('overlaps assigned', { pay_type: 'hourly', amount: 80, hours: 2, miles: 4 }, 'skip',
      [[new Date(2026, 11, 8, 11, 30), new Date(2026, 11, 8, 13, 0)]]);
check('clear of assigned', { pay_type: 'hourly', amount: 80, hours: 2, miles: 4, travel_paid: 55 }, 'request',
      [[new Date(2026, 11, 8, 13, 0), new Date(2026, 11, 8, 14, 0)]]);
// The promise: no counter and no request ever leaves you under $130 for the first 2 h + $55 dispatch.
let worst = Infinity, n = 0;
for (const pay_type of ['fixed', 'hourly', 'blended', 'per_device'])
  for (let amount = 20; amount <= 900; amount += 7)
    for (const hours of [0.5, 1, 1.5, 2, 3, 4, 8, null])
      for (const miles of [1, 9, 12.5, 15, 22]) {
        const d = decide({ pay_type, amount, hours, miles, first_hours: 1, extra_rate: 50, devices: 3, start: T });
        if (d.action === 'skip') continue;
        n++;
        const wo = { pay_type, amount, hours, first_hours: 1, extra_rate: 50, devices: 3 };
        const h = Math.max(hours || 2, 2);
        const posted = pay_type === 'fixed' ? amount : pay_type === 'hourly' ? amount * h
                     : pay_type === 'blended' ? amount + 50 * Math.max(0, h - 1) : amount * 3;
        const get = d.action === 'request' ? posted : d.offer.keep_pay ? posted + d.offer.dispatch : d.offer.total_min;
        worst = Math.min(worst, get);
      }
console.log(`${worst >= 185 ? 'ok  ' : 'FAIL'} ${n} jobs taken or countered; the least any trip pays is $${worst}`);
fails += worst < 185;
console.log(fails ? `${fails} FAILED` : 'all rules ok');
process.exit(fails ? 1 : 0);
