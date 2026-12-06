// rules.js - the owner's Field Nation rules: skip, request or counter one work order. Pure: no network, no browser.
// test_rules.mjs and test_normalize.mjs check the answers.
// A work order arrives normalised (see background.js):
//   id, title, buyer, pay_type 'fixed'|'hourly'|'blended'|'per_device', amount, hours, first_hours, extra_rate,
//   devices, travel_paid, miles (one way, as Field Nation shows it), start, end (Date or null)

export const DEFAULTS = {
  radius_miles: 22,          // skip anything farther (one way)
  floor_rate: 60,            // skip anything under this effective $/hour ...
  min_hours: 2,              // ... with short jobs counted as this many hours
  target_rate: 65,           // counter: blended, first min_hours at target_rate, then target_rate/hour
  dispatch_fee: 55,          // every trip: this dispatch fee ...
  dispatch_free_miles: 25,   // ... which covers this many miles,
  per_mile: 1.0,             // then this per mile over,
  round_trip: true,          // counting miles there and back
  // => you never leave the house for less than target_rate x min_hours + dispatch_fee ($130 + $55 = $185)
  road_factor: 1.0,          // if Field Nation's miles turn out to be straight-line
  busy_buffer_minutes: 60,   // keep this clear before and after work you're assigned
  request_if_at_target: true // posting already covers all of that: request as posted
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

  // What a trip must pay: the first min_hours at target_rate (more if the job is longer) plus the dispatch fee.
  const dispatch = dispatchCharge(miles, c);
  const dispatchAdd = Math.max(0, dispatch - num(wo.travel_paid));
  const { pay, hours } = payAndHours(wo, c);
  const tripMin = c.target_rate * c.min_hours + dispatch;          // $130 + $55 = $185 for a 2-hour job close by

  // Request as posted when the posting already covers your rate for its hours AND the dispatch fee:
  // countering a job that already pays you only loses it to someone who simply requested.
  if (c.request_if_at_target && rate >= c.target_rate && pay >= c.target_rate * hours + dispatchAdd)
    return D('request', `${money(rate)}/hr` + (dispatchAdd ? ` covers $${c.target_rate}/h plus your $${dispatch} dispatch`
                                                           : ' and dispatch is paid'), rate);

  const firstAmt = c.target_rate * c.min_hours;
  if (rate >= c.target_rate) {      // the pay is fine: keep it, add the dispatch fee
    const total = Math.round((pay + dispatchAdd) * 100) / 100;
    return D('counter', `${money(rate)}/hr is fine; adding $${dispatchAdd} dispatch (${miles.toFixed(0)} mi each way) = $${total}`,
             rate, { keep_pay: true, dispatch: dispatchAdd, total_min: total });
  }
  const maxHours = Math.max(hours, c.min_hours);
  return D('counter',
    `${money(rate)}/hr posted; countering $${firstAmt} for the first ${c.min_hours} h, $${c.target_rate}/h after, ` +
      `+ $${dispatchAdd} dispatch = at least $${firstAmt + dispatchAdd}`, rate,
    { keep_pay: false, pay_type: 'blended', first_hours: c.min_hours, first_amount: firstAmt,
      extra_rate: c.target_rate, max_hours: maxHours, dispatch: dispatchAdd, total_min: firstAmt + dispatchAdd,
      trip_min: tripMin,
      total_if_max: Math.round((firstAmt + c.target_rate * Math.max(0, maxHours - c.min_hours) + dispatchAdd) * 100) / 100 });
}
