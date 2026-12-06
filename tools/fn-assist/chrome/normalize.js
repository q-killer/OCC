// normalize.js - turns Field Nation's own work-order data (/v2/workorders, /v2/users/<id>/distance) into the shape
// rules.js expects. Pure: tested by test_normalize.mjs with values seen on the live site (Dec 2026).
//
// Field Nation's pay block (pay.type, pay.base{units,amount}, pay.additional{units,amount}):
//   fixed    base.amount = total;              pay.hours = buyer's estimate
//   hourly   base.amount = $/hour;             base.units = max hours
//   blended  base.amount = first block total;  base.units = block hours; additional = max extra hours @ $/hour
//   device   base.amount = $/device;           base.units = devices;    pay.hours = estimate

const utc = (s) => (s ? new Date(s.replace(' ', 'T') + 'Z') : null);

export function normalize(w, dist) {
  const p = w.pay || {}, b = p.base || {}, a = p.additional || {};
  const sw = (w.schedule || {}).service_window || {};
  const d = dist && dist[w.id];
  const wo = {
    id: w.id, title: w.title, buyer: (w.company || {}).name || '',
    miles: d ? d.driving_miles : null, crow_miles: d ? d.crow_miles : null, drive_minutes: d ? d.minutes : null,
    start: utc((sw.start || {}).utc), end: utc((sw.end || {}).utc), window: sw.mode || '',
    travel_paid: ((p.expenses || {}).sum || {}).all || 0,
    amount: b.amount, hours: null, pay_type: null
  };
  switch (p.type) {
    case 'fixed':   Object.assign(wo, { pay_type: 'fixed', hours: p.hours || null }); break;
    case 'hourly':  Object.assign(wo, { pay_type: 'hourly', hours: b.units || p.hours || null }); break;
    case 'blended': Object.assign(wo, { pay_type: 'blended', first_hours: b.units, extra_rate: a.amount,
                                        hours: (b.units || 0) + (a.units || 0) }); break;
    case 'device':  Object.assign(wo, { pay_type: 'per_device', devices: b.units, hours: p.hours || null }); break;
    default:        wo.pay_type = p.type || null;
  }
  return wo;
}

// /v2/users/<id>/distance answer -> { work_order_id: {driving_miles, crow_miles, minutes} }
export function distances(list) {
  const out = {};
  for (const x of list || [])
    out[x.work_order_id] = { driving_miles: (x.driving || {}).miles ?? null, crow_miles: (x.crow || {}).miles ?? null,
                             minutes: (x.driving || {}).time ? Math.round(x.driving.time / 60) : null };
  return out;
}

// Assigned work -> [start, end] pairs for the calendar check. A window longer than 12 h is not the job: use the
// job's own hours from its start instead.
export function busyFrom(results) {
  const out = [];
  for (const w of results || []) {
    const n = normalize(w, null);
    if (!n.start) continue;
    const len = Math.max(n.hours || 0, 2) * 3600e3;
    let end = n.end && n.end - n.start <= 12 * 3600e3 ? n.end : new Date(+n.start + len);
    if (end < +n.start + len) end = new Date(+n.start + len);
    out.push([n.start, end]);
  }
  return out;
}
