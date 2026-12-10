// rules.js - the owner's Field Nation rules: skip, request or counter one work order. Pure: no network, no browser.
// test_rules.mjs and test_normalize.mjs check the answers.
// A work order arrives normalised (see background.js):
//   id, title, buyer, pay_type 'fixed'|'hourly'|'blended'|'per_device', amount, hours, first_hours, extra_rate,
//   devices, travel_paid, miles (one way, as Field Nation shows it), start, end (Date or null)

export const DEFAULTS = {
  radius_miles: 22,          // skip anything farther (one way)
  floor_rate: 60,            // skip anything under this effective $/hour ...
  min_hours: 2,              // ... with short jobs counted as this many hours
  target_rate: 65,           // at or over this $/hour: request as posted; under it: counter at this rate
  dispatch_fee: 55,          // every trip: this dispatch fee ...
  dispatch_free_miles: 25,   // ... which covers this many miles,
  per_mile: 1.0,             // then this per mile over,
  round_trip: true,          // counting miles there and back
  // => a counter never asks less than the posting, and never under target_rate x min_hours + dispatch ($185)
  road_factor: 1.0,          // if Field Nation's miles turn out to be straight-line
  busy_buffer_minutes: 60    // keep this clear before and after work you're assigned
};

const num = (x, d = 0) => { const v = Number(x); return x === null || x === undefined || Number.isNaN(v) ? d : v; };
const H = 3600e3;

export function jobHours(wo) {
  let h = wo.hours;
  if ((h === null || h === undefined) && wo.start && wo.end) {
    h = (wo.end - wo.start) / H;
    if (h > 12) h = null;              // a multi-day window is not the job length
  }
  return h ? num(h) : null;
}

export function totalPay(wo, hours) {
  const amt = num(wo.amount);
  switch (wo.pay_type) {
    case 'fixed': return amt;
    case 'hourly': return hours ? amt * hours : null;
    case 'blended': {
      const fh = num(wo.first_hours);
      return amt + num(wo.extra_rate) * Math.max(0, (hours || fh) - fh);
    }
    case 'per_device': { const d = num(wo.devices); return d ? amt * d : null; }
    default: return null;
  }
}

function payAndHours(wo, c) {
  let h = jobHours(wo);
  if (!h && ['hourly', 'fixed', 'per_device'].includes(wo.pay_type)) h = c.min_hours;
  const pay = totalPay(wo, h);
  return pay === null || !h ? null : { pay, hours: Math.max(h, c.min_hours) };
}

export function effectiveRate(wo, c) {
  const x = payAndHours(wo, c);
  return x ? x.pay / x.hours : null;
}

export function dispatchCharge(milesOneWay, c) {
  const m = milesOneWay * c.road_factor * (c.round_trip ? 2 : 1);
  return Math.ceil(c.dispatch_fee + c.per_mile * Math.max(0, m - c.dispatch_free_miles));
}

export function conflicts(wo, busy, c) {
  const s = wo.start;
  if (!s) return null;
  const len = Math.max(jobHours(wo) || 0, c.min_hours) * H;
  let e = wo.end || new Date(+s + len);
  if (e - s > 12 * H) e = new Date(+s + len);
  const pad = c.busy_buffer_minutes * 60e3;
  for (const [bs, be] of busy || []) if (s < +be + pad && +bs < +e + pad) return [bs, be];
  return null;
}

const money = (x) => `$${x.toFixed(2)}`;

export function decide(wo, cfg = {}, busy = []) {
  const c = { ...DEFAULTS, ...cfg };
  const D = (action, reason, effective_rate = null, offer = {}) => ({ action, reason, effective_rate, offer });
  if (wo.miles === null || wo.miles === undefined) return D('skip', 'no distance shown');
  const miles = num(wo.miles);
  if (miles > c.radius_miles) return D('skip', `${miles.toFixed(0)} mi is past your ${c.radius_miles} mi radius`);

  let rate = effectiveRate(wo, c);
  if (rate === null) return D('skip', `can't work out the pay (${wo.pay_type || 'unknown pay type'}): check it yourself`);
  rate = Math.round(rate * 100) / 100;
  if (rate < c.floor_rate) return D('skip', `${money(rate)}/hr is under your $${c.floor_rate} floor`, rate);

  const hit = conflicts(wo, busy, c);
  if (hit) return D('skip', `overlaps work you have ${new Date(hit[0]).toLocaleString()}`, rate);

  // Counter only jobs under target_rate. At or over it, request as posted: countering a job that already pays
  // your rate only loses it to someone who simply requested (the owner's rule, 2026-12-09).
  if (rate >= c.target_rate) return D('request', `${money(rate)}/hr is at or over your $${c.target_rate}/h: request as posted`, rate);

  // The counter: blended, the first block (the job's hours, at least min_hours) at target_rate, then target_rate/hour,
  // plus the dispatch fee. It is never lower than the posting in any part: the first block is at least the posted
  // pay, and what the posting pays for that many hours, and the rate after it at least the posted extra rate.
  const dispatch = dispatchCharge(miles, c);
  const dispatchAdd = Math.max(0, dispatch - num(wo.travel_paid));
  const { pay, hours } = payAndHours(wo, c);
  const firstHours = Math.max(hours, c.min_hours);
  const firstAmt = Math.ceil(Math.max(c.target_rate * firstHours, pay, num(totalPay(wo, firstHours))));
  const extra = Math.max(c.target_rate, wo.pay_type === 'blended' ? num(wo.extra_rate) : 0,
                         wo.pay_type === 'hourly' ? num(wo.amount) : 0);
  const total = firstAmt + dispatchAdd;
  return D('counter',
    `${money(rate)}/hr posted (${money(pay)} for ${firstHours} h); countering $${firstAmt} for the first ${firstHours} h, ` +
      `$${extra}/h after` + (dispatchAdd ? `, + $${dispatchAdd} dispatch` : '') + ` = at least $${total}`, rate,
    { keep_pay: false, pay_type: 'blended', first_hours: firstHours, first_amount: firstAmt, extra_rate: extra,
      max_hours: firstHours, dispatch: dispatchAdd, total_min: total, posted_pay: pay });
}
