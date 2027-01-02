// telstar — the card that fills telstar's screen: panels of the house, the calendar, tasks and servers, or the music while it plays.

const HOUR = 36e5;
const DAY = 24 * HOUR;
const TZ = "Europe/Amsterdam";
// All cycling panels change together, at :00 and :30 of every minute.
const STEP = 30e3;

const PLAYER = "media_player.telstar";
const ALARM = "sensor.gos_pixel_7_next_alarm";
const SLEEP = "switch.bedroom_adaptive_lighting_bedroom_sleep_mode";
const PRESENCE = "binary_sensor.bedroom_sensor_presence";
const LAMPS = "light.bedroom_bedroom_lights";
const DOOR = "binary_sensor.myggbett_door_window_sensor";
const TEMPERATURE = "sensor.bedroom_sensor_temperature";
const HUMIDITY = "sensor.bedroom_sensor_humidity";
const POWER = "sensor.p1_meter_power";
const PHASES = [1, 2, 3].map((n) => `sensor.p1_meter_power_phase_${n}`);
const ENERGY = "sensor.p1_meter_energy_import";
const CO2 = "sensor.bedroom_air_co2";
const PHONE = "sensor.gos_pixel_7_battery_level";
const WASTE = "calendar.waste";
// What the screen warns about: gone, or with a battery that is running out.
const WATCHED = {
  "Bedroom sensor": [TEMPERATURE, "sensor.bedroom_sensor_battery"],
  "Door sensor": [DOOR, "sensor.myggbett_door_window_sensor_battery"],
  "Scroll wheel": [null, "sensor.bilresa_scroll_wheel_battery"],
  "Power meter": [POWER, null],
};

// Everforest dark, as on telstar's desktop.
const C = {
  ye: "#dbbc7f", or: "#e69875", gr: "#a7c080", aq: "#83c092", bl: "#7fbbb3", pu: "#d699b6", red: "#e67e80",
  fg: "#d3c6aa", mut: "#9da9a0", hi: "#fdf6e3", line: "#3d484d", bg: "#232a2e", panel: "#2d353b",
};
const PHASE_COLORS = ["#dbbc7f", "#a58f63", "#73684d"];
// By the start of the calendar's entity id; any other takes the next colour of the list.
const CALENDARS = { stalwart_calendar_lvdar: C.aq, feestdagen: C.ye, verjaardagen: C.pu, sailing: C.or, waste: C.mut };

// ---- Text, time and shapes ----

const esc = (s) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
const date = (t, options) => new Date(t).toLocaleDateString("en-GB", { timeZone: TZ, ...options });
const hm = (t) => new Date(t).toLocaleTimeString("nl-NL", { timeZone: TZ, hour: "2-digit", minute: "2-digit" });
const hh = (t) => hm(t).slice(0, 2);
const hours = (t) => +hh(t) + +hm(t).slice(3) / 60;
// Local midnight, also on the days the clock changes.
const midnight = (t) => {
  const [y, m, d] = new Date(t).toLocaleDateString("sv", { timeZone: TZ }).split("-").map(Number);
  const summer = Date.UTC(y, m - 1, d) - 2 * HOUR;
  return hm(summer) === "00:00" ? summer : summer + HOUR;
};
// Noon of a day is never ambiguous, so days are counted from there.
const addDays = (day, n) => midnight(day + 12 * HOUR + n * DAY);
const until = (ms) => {
  const m = Math.max(0, Math.round(ms / 6e4));
  return m < 60 ? `${m} min` : `${Math.floor(m / 60)} h${m % 60 ? ` ${m % 60} min` : ""}`;
};

const svg = (w, h, body) => `<svg width="${w}" height="${h}" viewBox="0 0 ${w} ${h}">${body}</svg>`;
const path = (points, x, y) => points.map((p, i) => `${i ? "L" : "M"}${x(p[0]).toFixed(1)} ${y(p[1]).toFixed(1)}`).join("");
const area = (points, x, y, bottom) =>
  points.length ? `${path(points, x, y)}L${x(points.at(-1)[0]).toFixed(1)} ${bottom}L${x(points[0][0]).toFixed(1)} ${bottom}Z` : "";
const stroke = (d, color, width = 3) =>
  `<path d="${d}" fill="none" stroke="${color}" stroke-width="${width}" stroke-linejoin="round" stroke-linecap="round"/>`;
const label = (x, y, text, { anchor = "start", size = 22, color = C.mut } = {}) =>
  `<text x="${x}" y="${y}" text-anchor="${anchor}" style="font-size:${size}px;fill:${color}">${text}</text>`;
const smooth = (points, n) =>
  points.map((p, i) => {
    const near = points.slice(Math.max(0, i - n), i + n + 1);
    return [p[0], near.reduce((sum, q) => sum + q[1], 0) / near.length];
  });
const ticks = (from, to, step) => {
  const found = [];
  for (let day = midnight(from); day <= to; day = addDays(day, 1))
    for (let h = 0; h < 24; h += step) {
      const t = day + h * HOUR;
      if (t >= from && t <= to) found.push(t);
    }
  return found;
};

const weatherIcon = (condition, size) => {
  const cloud = `<path d="M12 30a8 8 0 0 1 1-16 11 11 0 0 1 21 3 7 7 0 0 1 0 13z" fill="none" stroke="${C.fg}" stroke-width="2.5"/>`;
  const drops = [14, 23, 32].map((x) => `<path d="M${x} 35l-2 6" stroke="${C.bl}" stroke-width="3" stroke-linecap="round"/>`).join("");
  const flakes = [14, 23, 32].map((x) => `<circle cx="${x}" cy="38" r="2.5" fill="${C.hi}"/>`).join("");
  const rays = [...Array(8)].map((_, i) => `<path d="M23 7v4" stroke="${C.ye}" stroke-width="2.5" stroke-linecap="round" transform="rotate(${i * 45} 23 23)"/>`).join("");
  const sun = `<circle cx="23" cy="23" r="8" fill="none" stroke="${C.ye}" stroke-width="2.5"/>${rays}`;
  const moon = `<path d="M30 28A13 13 0 1 1 20 10a11 11 0 0 0 10 18z" fill="none" stroke="${C.ye}" stroke-width="2.5"/>`;
  const peek = `<path d="M31 5v3M41 9l-2 2M44 19h-3M24 9l2 2" stroke="${C.ye}" stroke-width="2.5" stroke-linecap="round"/><path d="M26 13a7 7 0 0 1 12 7" fill="none" stroke="${C.ye}" stroke-width="2.5"/>`;
  const shape = /snow/.test(condition) ? cloud + flakes
    : /rain|pour|hail|lightning/.test(condition) ? cloud + drops
    : condition === "sunny" ? sun
    : condition === "clear-night" ? moon
    : condition === "partlycloudy" ? peek + cloud
    : cloud;
  return `<svg width="${size}" height="${size}" viewBox="0 0 46 46">${shape}</svg>`;
};
const WEATHER = {
  "clear-night": "clear", cloudy: "cloudy", exceptional: "extreme", fog: "fog", hail: "hail", lightning: "thunder", "lightning-rainy": "thunder",
  partlycloudy: "partly cloudy", pouring: "heavy rain", rainy: "rain", snowy: "snow", "snowy-rainy": "sleet", sunny: "sunny", windy: "windy", "windy-variant": "windy",
};

const head = (title, right = "") => `<div class="head"><span>${title}</span><span class="right">${right}</span></div>`;
const num = (value, unit = "", size = 60) => `<span class="num" style="font-size:${size}px">${value}${unit ? `<small>${unit}</small>` : ""}</span>`;
const dots = (count, index, x, y) =>
  `<div class="dots" style="left:${x}px;top:${y}px">${[...Array(count)].map((_, i) => `<i${i === index % count ? ' class="on"' : ""}></i>`).join("")}</div>`;

// ---- Air ----

// Name, key, where fair and poor begin, and the end of the scale; particles in µg/m³. Outside as the European index.
const INSIDE = [["PM2.5", "pm25", 5, 15, 50], ["PM10", "pm10", 15, 45, 120], ["VOC", "voc", 150, 250, 500], ["NOx", "nox", 20, 150, 500]];
const OUTSIDE = [["PM2.5", "pm25", 5, 15, 50], ["PM10", "pm10", 15, 45, 120], ["NO₂", "no2", 10, 25, 60], ["Ozone", "o3", 60, 100, 120]];
const meters = (w, rows, values) =>
  rows.filter(([, key]) => Number.isFinite(values[key])).map(([name, key, fair, poor, end]) => {
    const v = values[key];
    const g = v <= fair ? v / fair : v <= poor ? 1 + (v - fair) / (poor - fair) : 2 + Math.min(1, (v - poor) / (end - poor));
    const zone = v <= fair ? 0 : v <= poor ? 1 : 2;
    const bw = w - 160;
    const zones = [C.gr, C.ye, C.red].map((c, i) =>
      `<rect x="${(i * bw) / 3 + 1}" y="5" width="${bw / 3 - 2}" height="6" rx="3" fill="${c}" opacity="${i === zone ? 0.9 : 0.25}"/>`).join("");
    const mark = `<circle cx="${Math.max(7, Math.min(bw - 7, (g * bw) / 3))}" cy="8" r="7" fill="${C.hi}"/>`;
    return `<div class="meter"><span class="mut">${name}</span>${svg(bw, 16, zones + mark)}<span>${Math.round(v)}</span></div>`;
  }).join("");
const aqi = (v) =>
  !Number.isFinite(v) ? ["", C.fg] : v <= 20 ? ["Good", C.gr] : v <= 40 ? ["Fair", C.ye] : v <= 60 ? ["Moderate", C.or] : ["Poor", C.red];
// The limits of the notifications in Home Assistant: 1000 ppm, and 65% with 2 g/m³ less outside.
const quality = (a) =>
  a.co2 > 1400 ? ["Very stuffy", C.red] : a.co2 > 1000 ? ["Stuffy", C.or] : a.pm25 > 15 || a.voc > 250 || a.nox > 150 ? ["Polluted", C.or] : ["Good", C.gr];
const qualityLabel = (a) => (a ? `<span style="color:${quality(a)[1]}">${quality(a)[0]}</span>` : "");
const advice = (m) => {
  const damp = m.humidity > 65;
  if (m.air?.co2 > 1000) return m.out.pm25 > 25 ? "Stuffy, but the air outside is dirty" : "Open the window for 10 minutes";
  if (damp) return m.absIn - m.absOut >= 2 ? "Open the window wide: outside is drier" : "Damp, but outside is no drier";
  return m.air ? "No need to open the window" : "Humidity is fine";
};

// ---- Calendar ----

const eventsOf = (m, from, to) => m.events.filter((e) => e.start < to && (e.end > from || (e.start === e.end && e.start >= from)));

// ---- Panels: a model and a size in, markup out ----

const PANELS = {
  clock(m, w, h) {
    const size = Math.min(w * 0.4, h * 0.46);
    const note = m.notes.length ? m.notes[m.step % m.notes.length] : null;
    return `<div class="clock" style="font-size:${size}px">${hm(m.now)}</div>
      <div style="font-size:30px;margin-top:${size * 0.13}px">${date(m.now, { weekday: "long", day: "numeric", month: "long" })}</div>
      ${note ? `<div class="cut" style="color:${note[1]}">${esc(note[0])}</div>` : ""}
      <div class="foot row spread"><span class="mut">Alarm</span><span class="hi" style="font-size:34px">${m.alarm ? hm(m.alarm) : "none"}</span><span class="mut">${m.alarm ? `in ${until(m.alarm - m.now)}` : ""}</span></div>`;
  },

  weather(m, w, h) {
    const o = m.weather;
    const title = [WEATHER[o.state] ?? "", Number.isFinite(o.feels) && `feels ${Math.round(o.feels)}°`, Number.isFinite(o.gusts) && `gusts ${Math.round(o.gusts)} kn`].filter(Boolean).join(", ");
    const now = `${head("Outside", title)}<div class="row" style="gap:16px;margin-top:-4px">${weatherIcon(o.state, 58)}${Number.isFinite(o.temperature) ? num(`${o.temperature.toFixed(1)}°`) : ""}
      <div class="lines">${[...o.alerts.map((a) => `<span style="color:${a[1]}">${esc(a[0])}</span>`), `<span class="mut">Sun ${hm(o.rise)} to ${hm(o.set)}</span>`].slice(0, 2).join("<br>")}</div></div>`;
    const f = m.forecast.filter((q) => q.t > m.now - HOUR).slice(0, 13);
    if (f.length < 2) return now;
    const gh = h - 118;
    const temperatures = f.map((q) => q.temperature);
    const low = Math.min(...temperatures);
    const range = Math.max(Math.max(...temperatures) - low, 3);
    const dx = (w - 40) / (f.length - 1);
    const x = (i) => 20 + i * dx;
    const y = (v) => 72 - ((v - low) / range) * 36;
    const bottom = gh - 34;
    const rain = f.map((q, i) => {
      const bar = Math.max(4, Math.min(q.rain * 34, gh - 110));
      return q.rain ? `<rect x="${x(i) - dx * 0.36}" y="${bottom - bar}" width="${dx * 0.72}" height="${bar}" rx="3" fill="${C.bl}" opacity=".45"/>` : "";
    }).join("");
    const names = f.map((q, i) =>
      i % 2 ? "" : label(x(i), y(q.temperature) - 13, `${Math.round(q.temperature)}°`, { anchor: "middle", color: C.fg }) + label(x(i), gh - 4, hh(q.t), { anchor: "middle" })).join("");
    return `${now}<div class="foot">${svg(w, gh, rain + names + stroke(path(f.map((q, i) => [i, q.temperature]), x, y), C.bl, 4))}</div>`;
  },

  power(m, w, h) {
    const p = m.power;
    const phases = p.now.map((v, i) => `<b style="color:${i === 2 ? "#948662" : PHASE_COLORS[i]}">L${i + 1}</b> ${(v / 1e3).toFixed(1)}`).join("&ensp;");
    const sub = [Number.isFinite(p.low) && `${(p.low / 1e3).toFixed(1)} to ${(p.high / 1e3).toFixed(1)} kW today`, m.servers?.kwh && `endeavour ${m.servers.kwh.toFixed(1)} kWh in 24 hours`].filter(Boolean);
    const now = `${head("House power", phases)}<div class="row" style="gap:28px">${num((p.total / 1e3).toFixed(1), "kW")}<div class="lines mut">${sub.join("<br>")}</div></div>`;
    if (!p.phases.every((s) => s.length)) return now;
    const bars = Math.min(230, w * 0.3);
    const cw = w - bars - 36;
    const gh = h - 100;
    const bottom = gh - 32;
    const from = m.now - DAY;
    const x = (t) => ((t - from) / DAY) * cw;
    // Stacked by time: a phase may lack a sample.
    const samples = p.phases.map((s) => new Map(s));
    const times = p.phases[0].map((q) => q[0]).filter((t) => t >= from);
    let base = times.map((t) => [t, 0]);
    const layers = samples.map((s) => {
      const lower = base;
      base = lower.map(([t, v]) => [t, v + Math.max(0, s.get(t) ?? 0)]);
      return [lower, base];
    });
    const max = Math.max(4000, ...base.map((q) => q[1])) * 1.05;
    const y = (v) => bottom - (v / max) * bottom;
    const stack = layers.map(([lower, upper], i) =>
      `<path d="${path(upper, x, y)}${[...lower].reverse().map((q) => `L${x(q[0]).toFixed(1)} ${y(q[1]).toFixed(1)}`).join("")}Z" fill="${PHASE_COLORS[i]}"/>`).join("");
    const axis = ticks(from, m.now, 12).map((t) => label(Math.min(x(t), cw - 30), gh - 4, hm(t), { anchor: x(t) < 36 ? "start" : "middle" })).join("");
    const most = Math.max(1, ...p.days.map((d) => d[1]));
    const bw = bars / 5;
    const days = p.days.map(([t, v], i) => {
      const bar = (v / most) * (gh - 64);
      return `<rect x="${i * bw + 3}" y="${bottom - bar}" width="${bw - 8}" height="${bar}" rx="4" fill="${t === midnight(m.now) ? C.ye : C.line}"/>`
        + label(i * bw + bw / 2, bottom - bar - 8, Math.round(v), { anchor: "middle", size: 20, color: C.fg })
        + label(i * bw + bw / 2, gh - 4, date(t, { weekday: "short" }).slice(0, 2), { anchor: "middle", size: 20 });
    }).join("");
    return `${now}<div class="foot row" style="gap:36px">${svg(cw, gh, stack + axis)}${svg(bars, gh, days)}</div>`;
  },

  // Bedroom and air.
  room(m, w, h) {
    const a = m.air;
    const graph = (points, gh, low, high, color, extra = () => "") => {
      if (points.length < 2) return svg(w, gh, "");
      const x = (t) => ((t - points[0][0]) / Math.max(1, m.now - points[0][0])) * w;
      const y = (v) => gh - ((v - low) / (high - low)) * gh;
      return svg(w, gh, `<path d="${area(points, x, y, gh)}" fill="${color}" opacity=".16"/>${extra(y)}${stroke(path(points, x, y), color)}`);
    };
    let middle;
    if (a) {
      const limit = (y) => `<path d="M0 ${y(1000)}H${w}" stroke="${C.or}" stroke-width="2" stroke-dasharray="4 7"/>`;
      middle = `<div class="row spread gap"><span class="mut">CO₂, 24 hours</span><span class="hi">${Math.round(a.co2)} ppm</span></div>
        ${graph(a.series, h - 484, 400, Math.max(1500, ...a.series.map((q) => q[1])), C.aq, limit)}<div style="margin-top:20px">${meters(w, INSIDE, a)}</div>`;
    } else {
      const s = smooth(m.temperatures, 2);
      const values = s.map((q) => q[1]);
      middle = `<div class="row spread gap mut"><span>Temperature, 24 hours</span></div>${graph(s, h - 430, Math.min(...values) - 0.5, Math.max(...values) + 0.3, C.or)}`;
    }
    return `${head("Bedroom", qualityLabel(a))}${PANELS.climate(m)}<div class="advice">${advice(m)}</div>${middle}
      <div class="foot">${Number.isFinite(m.out.aqi) ? `<div class="row spread"><span class="mut">Outside</span><span>${aqi(m.out.aqi)[0]}</span></div>` : ""}${meters(w, a ? OUTSIDE.slice(0, 1) : OUTSIDE, m.out)}</div>`;
  },

  climate: (m) => `<div class="row" style="gap:36px">${Number.isFinite(m.temperature) ? num(`${m.temperature.toFixed(1)}°`) : num("–")}${Number.isFinite(m.humidity) ? num(Math.round(m.humidity), "%") : ""}</div>`,

  // The same in little height, for the music screen.
  roomwide(m, w) {
    const half = (w - 40) / 2;
    const right = m.air
      ? `${num(Math.round(m.air.co2), "ppm CO₂", 48)}<div style="margin-top:8px">${meters(half, INSIDE.filter((r) => r[1] !== "pm10"), m.air)}</div>`
      : `<span class="mut">Outside</span>${meters(half, OUTSIDE.filter((r) => r[1] !== "pm10"), m.out)}`;
    return `${head("Bedroom", qualityLabel(m.air))}<div class="row spread" style="align-items:flex-start"><div style="width:${half}px">${PANELS.climate(m)}<div style="margin-top:26px">${advice(m)}</div></div><div>${right}</div></div>`;
  },

  // Late and today first, then what is started or next, then by date, then Taskwarrior's urgency.
  tasks(m, w, h) {
    if (!m.tasks) return `${head("Tasks")}<div class="mut">No tasks received</div>`;
    const today = midnight(m.now);
    const isNext = (t) => t.tags.includes("next");
    const rank = (t) => {
      const day = t.due ? midnight(t.due) : Infinity;
      return day > today && (t.started || isNext(t)) ? today + 1 : day;
    };
    const list = [...m.tasks].sort((a, b) => (rank(a) === rank(b) ? 0 : rank(a) - rank(b)) || b.urgency - a.urgency);
    const late = list.filter((t) => t.due && t.due < m.now).length;
    const due = list.filter((t) => t.due >= m.now && midnight(t.due) === today).length;
    const when = (t) => {
      if (!t.due) return t.started ? ["started", C.gr] : isNext(t) ? ["next", C.hi] : ["", C.mut];
      const days = Math.round((midnight(t.due) - today) / DAY);
      if (t.due < m.now) return [days ? `${-days} d late` : "late", C.red];
      if (days < 2) return days ? ["tomorrow", C.ye] : ["today", C.or];
      return days < 7 ? [date(t.due, { weekday: "short" }), C.fg] : [date(t.due, { day: "numeric", month: "short" }), C.mut];
    };
    const mark = (t) => {
      const color = t.started ? C.gr : ({ H: C.red, M: C.ye, L: C.bl })[t.priority] ?? C.mut;
      return `<svg width="20" height="20"><circle cx="10" cy="10" r="8" fill="${t.started ? color : "none"}" stroke="${color}" stroke-width="${t.priority === "H" ? 4 : 2.5}"/>${t.started ? `<path d="M7.5 5.8l6.5 4.2-6.5 4.2z" fill="${C.panel}"/>` : ""}</svg>`;
    };
    const rows = Math.floor((h - 40) / 40);
    const shown = list.length > rows ? rows - 1 : rows;
    // A list without dates needs no column for them.
    const dated = list.some((t) => when(t)[0]);
    const total = [late && `<span style="color:${C.red}">${late} late</span>`, due && `<span style="color:${C.or}">${due} today</span>`, `${list.length} open`].filter(Boolean).join(", ");
    return head("Tasks", m.tasksSince ? `since ${hm(m.tasksSince)}` : total)
      + list.slice(0, shown).map((t) => `<div class="entry">${dated ? `<i style="color:${when(t)[1]};width:108px">${when(t)[0]}</i>` : ""}${mark(t)}<span class="grow"${isNext(t) ? ' style="color:#fdf6e3;font-weight:600"' : ""}>${esc(t.name)}</span><em>${esc(t.project)}</em></div>`).join("")
      + (list.length > shown ? `<div class="entry mut">and ${list.length - shown} more</div>` : "");
  },

  day(m, w, h) {
    const from = midnight(m.now);
    const events = eventsOf(m, from, addDays(from, 1));
    const whole = events.filter((e) => e.whole);
    const timed = events.filter((e) => !e.whole);
    const chips = whole.slice(0, 3).map((e, i) =>
      `<div class="chip" style="--c:${e.color}">${i === 2 && whole.length > 3 ? `and ${whole.length - 2} more` : `${e.task ? "Due: " : ""}${esc(e.title)}`}</div>`);
    const top = head(date(from, { weekday: "long", day: "numeric", month: "long" }), "Today") + chips.join("");
    const left = h - 48 - chips.length * 50;
    if (!timed.length) {
      const coming = m.events.filter((e) => e.start > m.now && !e.whole).slice(0, Math.max(0, Math.floor((left - 82) / 78)));
      return `${top}<div class="hi" style="margin:16px 0 24px;font-size:34px">No appointments today</div>`
        + coming.map((e) => `<div class="chip two" style="--c:${e.color}"><span class="mut">${date(e.start, { weekday: "short", day: "numeric", month: "short" })}, ${hm(e.start)}</span><br>${esc(e.title)}</div>`).join("");
    }
    const hour = (t) => Math.max(0, Math.min(24, (t - from) / HOUR));
    const first = Math.min(Math.floor(hour(timed[0].start)), Math.floor(hour(m.now)), 18);
    const last = Math.max(first + 6, Math.ceil(Math.max(hour(m.now), ...timed.map((e) => hour(e.end)))));
    const unit = left / (last - first);
    const columns = [];
    const placed = timed.map((e) => {
      let k = columns.findIndex((end) => end <= e.start);
      if (k < 0) k = columns.length;
      columns[k] = e.end;
      return [e, k];
    });
    const cw = (w - 84) / columns.length;
    const lines = [...Array(last - first)].map((_, i) =>
      `<div class="hour" style="top:${i * unit}px">${i % (unit < 34 ? 2 : 1) ? "" : `${String(first + i).padStart(2, "0")}:00`}</div>`).join("");
    const blocks = placed.map(([e, k]) => {
      const y = (hour(e.start) - first) * unit;
      const bh = Math.max(34, (hour(e.end) - first) * unit - y - 4);
      return `<div class="chip block" style="--c:${e.color};left:${84 + k * cw}px;width:${cw - 6}px;top:${y + 2}px;height:${bh}px${e.end < m.now ? ";opacity:.55" : ""}">${esc(e.title)}${bh > 64 ? `<br><span class="mut">${hm(e.start)} to ${hm(e.end)}</span>` : ""}</div>`;
    }).join("");
    return `${top}<div style="position:relative;height:${left}px">${lines}${blocks}<div class="now" style="top:${(hour(m.now) - first) * unit}px"></div></div>`;
  },

  // Seven days from today: what is over needs no room.
  week(m, w, h) {
    const today = midnight(m.now);
    const rh = (h - 44) / 7;
    const single = rh < 62;
    const most = single ? 3 : 4;
    return head("Next 7 days") + [...Array(7)].map((_, i) => {
      const day = addDays(today, i);
      const events = eventsOf(m, day, addDays(day, 1));
      const shown = events.length > most ? most - 1 : most;
      const columns = single && events.length > 1 ? Math.min(3, events.length) : events.length > 2 ? 2 : 1;
      const cells = events.slice(0, shown).map((e) =>
        `<div class="cut"><i class="${e.task ? "ring" : "dot"}" style="--c:${e.color}"></i>${e.whole ? "" : `<span class="mut">${hm(e.start)}</span> `}${esc(e.title)}</div>`).join("");
      return `<div class="weekday" style="height:${rh}px"><div${i ? "" : ' class="today"'}><span>${date(day, { weekday: "short" })}</span><span>${date(day, { day: "numeric" })}</span></div>
        <div style="grid-template-columns:repeat(${columns},1fr)">${cells}${events.length > shown ? `<div class="mut">and ${events.length - shown} more</div>` : ""}</div></div>`;
    }).join("");
  },

  month(m, w, h) {
    const today = midnight(m.now);
    const { first, rows, start } = monthGrid(m.now);
    const next = addDays(first, 32);
    const rh = (h - 76) / rows;
    const fit = Math.max(1, Math.floor((rh - 36) / 25));
    const cells = [...Array(rows * 7)].map((_, i) => {
      const day = addDays(start, i);
      const events = eventsOf(m, day, addDays(day, 1));
      const other = day < first || date(day, { month: "numeric" }) !== date(first, { month: "numeric" });
      const shown = events.length > fit ? fit - 1 : fit;
      return `<div style="height:${rh}px;opacity:${other ? 0.35 : day < today ? 0.55 : 1}"><span${day === today ? ' class="today"' : ""}>${date(day, { day: "numeric" })}</span>
        ${events.slice(0, shown).map((e) => `<div class="mini${e.task ? " task" : ""}" style="--c:${e.color}">${esc(e.title)}</div>`).join("")}${events.length > shown ? `<div class="mini mut" style="--c:transparent">+${events.length - shown}</div>` : ""}</div>`;
    }).join("");
    return `${head(date(first, { month: "long", year: "numeric" }))}<div class="month">${["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"].map((d) => `<span class="mut">${d}</span>`).join("")}${cells}</div>`;
  },

  automations(m, w, h) {
    const rows = Math.floor((h - 40) / 40);
    const next = m.next.slice(0, 2);
    const entry = (time, color, name, count = 1) => `<div class="entry"><i style="color:${color}">${time}</i><span>${esc(name)}${count > 1 ? ` <em>×${count}</em>` : ""}</span></div>`;
    const recent = m.runs.filter((r) => m.now - r.t < DAY).reduce((sum, r) => sum + r.count, 0);
    return head("Automations", `${recent} ${recent === 1 ? "run" : "runs"} in 24 hours`)
      + next.map((r) => entry(hm(r.t), C.bl, r.name)).join("")
      + m.runs.slice(0, rows - next.length).map((r) => (midnight(r.t) === midnight(m.now) ? entry(hm(r.t), C.gr, r.name, r.count) : entry(date(r.t, { weekday: "short" }), C.mut, r.name, r.count))).join("");
  },

  servers(m) {
    const s = m.servers;
    if (!s) return `${head("Servers")}<div style="color:${C.or}">No figures received</div>`;
    const alerts = s.alerts.length ? `<span style="color:${C.ye}">${s.alerts.length === 1 ? esc(s.alerts[0]) : `${s.alerts.length} alerts`}</span>` : `<span style="color:${C.gr}">All fine</span>`;
    const use = (v) => (Number.isFinite(v) ? `<span class="row" style="gap:12px"><span class="bar"><i style="width:${v}%;background:${v > 85 ? C.red : C.aq}"></i></span><u>${Math.round(v)}%</u></span>` : "<span></span>");
    const facts = [
      `${s.pods} pods`, `${Math.round(s.watts)} W`, `backup ${hm(s.backup * 1e3)}`,
      `${Math.round(s.mediaFree / 1e9)} GB free`, `${Math.round(s.received / 1e9)} GB in`, `${Number(s.blocked).toLocaleString("en")} blocked`,
    ];
    return `${head("Servers", alerts)}<div class="servers"><span></span><em>CPU</em><em>Memory</em><em>Disk</em>
      ${Object.keys(s.up).sort().map((n) => `<span style="color:${s.up[n] ? C.fg : C.red}">${esc(n)}</span>${[s.cpu, s.memory, s.disk].map((v) => use(v[n])).join("")}`).join("")}</div>
      <div class="foot facts">${facts.map((f) => `<span>${f}</span>`).join("")}</div>`;
  },

  lanes(m, w, h) {
    const left = 112;
    const from = m.now - DAY;
    const x = (t) => left + ((Math.max(t, from) - from) / DAY) * (w - left);
    const gh = h - 44;
    const lh = (gh - 36) / m.lanes.length;
    const bar = Math.min(30, lh * 0.62);
    const rows = m.lanes.map((lane, i) => {
      const mid = i * lh + lh / 2;
      const marks = lane.points
        ? lane.points.filter((t) => t > from).map((t) => `<circle cx="${x(t)}" cy="${mid}" r="${bar * 0.3}" fill="${lane.color}"/>`)
        : lane.spans.filter((s) => s[1] > from).map((s) => `<rect x="${x(s[0]).toFixed(1)}" y="${mid - bar / 2}" width="${Math.max(4, x(s[1]) - x(s[0])).toFixed(1)}" height="${bar}" rx="5" fill="${lane.color}"/>`);
      return `${label(0, mid + 8, lane.name, { color: C.fg })}<rect x="${left}" y="${mid - bar / 2}" width="${w - left}" height="${bar}" rx="5" fill="${C.line}" opacity=".45"/>${marks.join("")}`;
    }).join("");
    const axis = ticks(from, m.now, 3).filter((t) => x(t) > left + 16 && x(t) < w - 20).map((t) => label(x(t), gh - 4, hh(t), { anchor: "middle" })).join("");
    return head("Last 24 hours") + svg(w, gh, rows + axis);
  },

  night(m) {
    const n = m.night;
    if (!n) return `${head("Last night")}<div class="mut">Sleep mode was not on</div>`;
    const minutes = Math.round((n.end - n.start) / 6e4);
    const facts = [n.low !== undefined && ["Temperature", `${n.low.toFixed(1)}° to ${n.high.toFixed(1)}°`], n.co2 && ["CO₂", `${n.co2} ppm`], n.peak && ["CO₂ at most", `${Math.round(n.peak)} ppm`]].filter(Boolean);
    return `${head("Last night", `${hm(n.start)} to ${hm(n.end)}`)}<span class="num" style="font-size:60px">${Math.floor(minutes / 60)}<small>h</small> ${minutes % 60}<small>min</small></span>
      <div class="foot">${facts.map(([a, b]) => `<div class="row spread" style="height:38px"><span class="mut">${a}</span><span>${b}</span></div>`).join("")}</div>`;
  },

  music(m) {
    const s = m.music;
    const cover = (url, css) => (url ? `<img src="${esc(url)}" alt="" style="${css}">` : `<div style="${css};background:${C.line}"></div>`);
    const next = s.next
      ? `<div class="mut" style="position:absolute;left:790px;top:554px">Next</div>${cover(s.next.art, "position:absolute;left:790px;top:600px;width:200px;height:200px;border-radius:10px;opacity:.8")}
        <div style="position:absolute;left:790px;width:280px;top:832px"><div class="two-lines" style="font-size:28px;line-height:1.2">${esc(s.next.title)}</div><div class="mut cut" style="margin-top:4px">${esc(s.next.artist)}</div></div>`
      : "";
    return `${cover(s.art, "position:absolute;left:50px;top:120px;width:680px;height:680px;border-radius:14px")}
      <div style="position:absolute;left:50px;width:680px;top:826px"><div class="hi cut" style="font-size:48px;line-height:1.15">${esc(s.title)}</div><div class="cut" style="font-size:30px">${esc(s.artist)}</div>
      ${s.duration ? '<div class="progress"><i></i></div>' : ""}</div>${next}`;
  },
};

const monthGrid = (now) => {
  const today = midnight(now);
  const first = addDays(today, 1 - +date(today, { day: "numeric" }));
  const before = (new Date(first + 12 * HOUR).getUTCDay() + 6) % 7;
  const length = +date(addDays(addDays(first, 32), -+date(addDays(first, 32), { day: "numeric" })), { day: "numeric" });
  return { first, rows: Math.ceil((before + length) / 7), start: addDays(first, -before) };
};

// ---- Screens: which panel goes where, on a grid of 12 by 12 ----

const cell = (panel, column, row, columns, rows) => {
  const gap = 18, margin = 22;
  const cw = (1920 - 2 * margin - 11 * gap) / 12;
  const rh = (1080 - 2 * margin - 11 * gap) / 12;
  return { panel, x: margin + (column - 1) * (cw + gap), y: margin + (row - 1) * (rh + gap), w: columns * cw + (columns - 1) * gap, h: rows * rh + (rows - 1) * gap };
};
const AGENDA = ["day", "week", "month"];
const CORNER = ["automations", "servers", "lanes", "night"];
const BESIDE_MUSIC = ["day", "tasks", "weather", "week"];
const screen = (m) => {
  if (m.music) {
    return {
      cells: [
        { panel: "music", x: 22, y: 22, w: 1100, h: 1036, cover: m.music.art },
        { panel: "clock", x: 1140, y: 22, w: 758, h: 300 },
        { panel: BESIDE_MUSIC[m.step % 4], x: 1140, y: 340, w: 758, h: 430 },
        { panel: "roomwide", x: 1140, y: 788, w: 758, h: 270 },
      ],
      dots: dots(4, m.step, 1519, 773),
    };
  }
  return {
    cells: [
      cell("clock", 1, 1, 3, 4), cell("weather", 4, 1, 4, 4), cell("power", 8, 1, 5, 4),
      cell("room", 1, 5, 3, 8), cell(AGENDA[m.step % 3], 4, 5, 5, 8), cell("tasks", 9, 5, 4, 4), cell(CORNER[m.step % 4], 9, 9, 4, 4),
    ],
    dots: dots(3, m.step, 881, 1064) + dots(4, m.step, 1586, 1064),
  };
};

const STYLE = `
:host{display:block;position:fixed;inset:0;background:${C.bg};overflow:hidden;pointer-events:none}
*{box-sizing:border-box}
#screen{position:absolute;left:0;top:0;width:1920px;height:1080px;transform-origin:0 0;color:${C.fg};font:400 26px/1.25 "Atkinson Hyperlegible Next",sans-serif}
.card{position:absolute;background:${C.panel};border-radius:16px;overflow:hidden}
.card>div{position:absolute;inset:0;padding:20px 28px 24px}
.card canvas{position:absolute;inset:0;width:100%;height:100%;opacity:.22}
svg{display:block;flex:none;overflow:visible}svg text{font-family:inherit}img{object-fit:cover;background:${C.line}}
.head{display:flex;justify-content:space-between;gap:20px;color:${C.mut};font-size:24px;height:40px;white-space:nowrap}.head .right{color:${C.fg};overflow:hidden;text-overflow:ellipsis}
.clock{font-weight:300;color:${C.hi};line-height:.95;letter-spacing:-.03em;margin-left:-.03em}
.num{color:${C.hi};line-height:1;letter-spacing:-.02em;white-space:nowrap}.num small{font-size:.45em;color:${C.mut};letter-spacing:0;margin-left:.15em}
.row{display:flex;align-items:center}.spread{justify-content:space-between}.gap{margin-bottom:10px}.mut{color:${C.mut}}.hi{color:${C.hi}}
.cut{white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.two-lines{display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden}
.foot{position:absolute;left:28px;right:28px;bottom:20px}.foot.row{align-items:flex-end}.lines{font-size:22px;line-height:1.3;white-space:nowrap;margin-left:12px}
.advice{margin:16px 0 22px;height:64px}.meter{display:flex;align-items:center;height:36px;font-size:24px}.meter>span:first-child{width:96px}.meter>span:last-child{width:64px;text-align:right}
.entry{display:flex;gap:14px;height:40px;align-items:center;white-space:nowrap}.entry i{font-style:normal;min-width:76px;flex:none}.entry em{font-style:normal;color:${C.mut}}.entry span{overflow:hidden;text-overflow:ellipsis}.entry .grow{flex:1}
.chip{background:color-mix(in srgb,var(--c) 20%,${C.panel});border-left:5px solid var(--c);border-radius:6px;padding:4px 12px;margin-bottom:8px;height:42px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.chip.two{height:70px;line-height:1.2}.chip.block{position:absolute;line-height:1.2;white-space:normal;margin:0}
.hour{position:absolute;left:0;right:0;border-top:1px solid ${C.line};color:${C.mut};font-size:21px;line-height:1.3}.now{position:absolute;left:74px;right:0;height:3px;background:${C.hi}}
.weekday{display:flex;gap:18px;align-items:center;border-top:1px solid ${C.line}}.weekday>div:first-child{width:92px;display:flex;justify-content:space-between}.weekday>div:last-child{flex:1;min-width:0;display:grid;gap:4px 14px;font-size:24px}.weekday .today{color:${C.hi};font-weight:600}
.dot,.ring{display:inline-block;width:10px;height:10px;border-radius:7px;margin-right:10px;background:var(--c)}.ring{width:13px;height:13px;margin-right:7px;background:none;border:2.5px solid var(--c);vertical-align:-1px}
.month{display:grid;grid-template-columns:repeat(7,1fr);font-size:21px}.month>span{height:32px;padding-left:6px}.month>div{border-top:1px solid ${C.line};padding:4px 4px 0 6px;min-width:0;overflow:hidden}.month .today{background:${C.hi};color:${C.bg};border-radius:14px;padding:1px 9px;margin-left:-6px;font-weight:600}
.mini{font-size:18px;line-height:23px;height:23px;margin-top:2px;border-left:4px solid var(--c);padding-left:5px;white-space:nowrap;overflow:hidden}.mini.task{border-left-style:dotted}
.servers{display:grid;grid-template-columns:130px 1fr 1fr 1fr;gap:6px 22px;align-items:center}.servers em{font-style:normal;color:${C.mut};font-size:22px}.servers u{text-decoration:none;width:58px;text-align:right}
.bar{flex:1;height:8px;border-radius:4px;background:${C.line};overflow:hidden}.bar i{display:block;height:100%}.facts{display:grid;grid-template-columns:3fr 3fr 4fr;color:${C.mut};font-size:24px;white-space:nowrap}
.progress{margin-top:22px;height:8px;border-radius:4px;background:#ffffff26;overflow:hidden}.progress i{display:block;height:100%;width:0;background:${C.fg}}
.dots{position:absolute;transform:translateX(-50%);display:flex;gap:10px}.dots i{width:9px;height:9px;border-radius:5px;background:${C.line}}.dots .on{background:${C.fg}}
`;

// ---- The card ----

class TelstarScreen extends HTMLElement {
  #hass;
  #data = { statistics: {}, temperatures: [], co2: [], days: [], forecast: [], history: {}, runs: [], errors: [], events: [] };
  #timers = [];
  #stops = [];
  #html = [];
  #stepping;
  #song = {};
  #track;
  #playing = false;
  #stopped;
  #pending = false;

  setConfig() {
    if (this.shadowRoot) return;
    this.attachShadow({ mode: "open" }).innerHTML = `<style>${STYLE}</style><div id="screen"></div>`;
  }

  set hass(hass) {
    const before = this.#hass;
    this.#hass = hass;
    if (!before) {
      if (this.isConnected) this.#start();
      return;
    }
    if (before.states === hass.states) return;
    this.#followPlayer();
    this.#draw();
  }

  connectedCallback() {
    if (this.#hass) this.#start();
  }

  disconnectedCallback() {
    this.#timers.splice(0).forEach(clearInterval);
    clearTimeout(this.#stepping);
    this.#stops.splice(0).forEach((stop) => stop.then((f) => f(), () => {}));
    clearTimeout(this.#stopped);
    this.#stopped = undefined;
    window.removeEventListener("resize", this.#fit);
  }

  #start() {
    if (this.#timers.length) return;
    const every = (ms, work) => {
      const run = () => Promise.resolve(work()).catch((error) => console.error("telstar:", error));
      run();
      this.#timers.push(setInterval(run, ms));
    };
    this.#fit();
    window.addEventListener("resize", this.#fit);
    this.#stops.push(this.#hass.connection.subscribeMessage((message) => {
      this.#data.forecast = (message.forecast ?? []).map((f) => ({ t: Date.parse(f.datetime), temperature: f.temperature, rain: f.precipitation ?? 0 }));
      this.#draw();
    }, { type: "weather/subscribe_forecast", entity_id: "weather.home", forecast_type: "hourly" }));
    every(5 * 6e4, () => this.#loadStatistics());
    every(6e4, () => this.#loadHistory());
    every(5 * 6e4, () => this.#loadCalendars());
    every(5 * 6e4, () => this.#loadErrors());
    // By the clock, so that a reload or a slow moment does not shift the rhythm.
    const step = () => {
      this.#draw();
      this.#stepping = setTimeout(step, STEP - (Date.now() % STEP));
    };
    step();
    // The clock and the song's position, without drawing anything else.
    every(1000, () => this.#tick());
    this.#followPlayer();
  }

  #fit = () => {
    const scale = Math.min(window.innerWidth / 1920, window.innerHeight / 1080);
    this.shadowRoot.getElementById("screen").style.transform = `scale(${scale})`;
  };

  #state(id) {
    const state = this.#hass.states[id]?.state;
    return state === undefined || state === "unavailable" || state === "unknown" ? undefined : state;
  }

  #number(id) {
    const state = this.#state(id);
    return state === undefined ? NaN : Number(state);
  }

  // ---- What has to be asked for ----

  async #statistics(start, period, types, ids) {
    const known = ids.filter((id) => this.#hass.states[id]);
    if (!known.length) return {};
    return this.#hass.callWS({ type: "recorder/statistics_during_period", start_time: new Date(start).toISOString(), statistic_ids: known, period, types });
  }

  async #loadStatistics() {
    const now = Date.now();
    const today = midnight(now);
    const [recent, room, days] = await Promise.all([
      this.#statistics(now - DAY, "5minute", ["mean", "min", "max"], [POWER, ...PHASES]),
      // Back to the evening before, for last night.
      this.#statistics(now - 1.5 * DAY, "5minute", ["mean"], [TEMPERATURE, CO2]),
      this.#statistics(addDays(today, -4), "day", ["change"], [ENERGY]),
    ]);
    const mean = (rows) => (rows ?? []).filter((r) => r.mean !== null).map((r) => [r.start, r.mean]);
    const d = this.#data;
    d.phases = PHASES.map((id) => mean(recent[id]));
    const since = (recent[POWER] ?? []).filter((r) => r.start >= today);
    d.low = since.length ? Math.min(...since.map((r) => r.min)) : NaN;
    d.high = since.length ? Math.max(...since.map((r) => r.max)) : NaN;
    d.temperatures = mean(room[TEMPERATURE]);
    d.co2 = mean(room[CO2]);
    d.days = (days[ENERGY] ?? []).map((r) => [r.start, r.change ?? 0]);
    this.#draw();
  }

  async #loadHistory() {
    const now = Date.now();
    const automations = Object.keys(this.#hass.states).filter((id) => id.startsWith("automation."));
    const [history, log] = await Promise.all([
      this.#hass.callWS({
        type: "history/history_during_period", start_time: new Date(now - 1.5 * DAY).toISOString(),
        entity_ids: [PRESENCE, LAMPS, DOOR, PLAYER, SLEEP], minimal_response: true, no_attributes: true, significant_changes_only: false,
      }),
      this.#hass.callWS({ type: "logbook/get_events", start_time: new Date(now - 3 * DAY).toISOString(), entity_ids: automations }),
    ]);
    this.#data.history = history;
    // Turning an automation on or off is logged too, with a state instead of a message.
    const runs = log.filter((e) => e.entity_id?.startsWith("automation.") && e.message && !e.state).map((e) => ({ t: e.when * 1e3, name: this.#automationName(e.name) })).sort((a, b) => b.t - a.t);
    this.#data.points = runs.map((r) => r.t);
    // Repeats within ten minutes count as one line.
    this.#data.runs = runs.reduce((list, r) => {
      const last = list.at(-1);
      if (last?.name === r.name && last.oldest - r.t < 6e5) {
        last.count++;
        last.oldest = r.t;
      } else list.push({ ...r, count: 1, oldest: r.t });
      return list;
    }, []);
    this.#draw();
  }

  #automationName(name) {
    const short = String(name ?? "").replace(/^Bedroom: /, "");
    return short.charAt(0).toUpperCase() + short.slice(1);
  }

  async #loadCalendars() {
    const now = Date.now();
    const { start, rows } = monthGrid(now);
    const end = Math.max(addDays(start, rows * 7), addDays(midnight(now), 31));
    const ids = Object.keys(this.#hass.states).filter((id) => id.startsWith("calendar.")).sort();
    const spare = Object.values(CALENDARS);
    const time = (t) => (t.dateTime ? Date.parse(t.dateTime) : midnight(Date.parse(`${t.date}T12:00:00Z`)));
    const lists = await Promise.allSettled(ids.map(async (id, i) => {
      const name = id.slice("calendar.".length);
      const color = Object.entries(CALENDARS).find(([start]) => name.startsWith(start))?.[1] ?? spare[i % spare.length];
      const events = await this.#hass.callApi("GET", `calendars/${id}?start=${new Date(start).toISOString()}&end=${new Date(end).toISOString()}`);
      return events.map((e) => ({
        // The full name does not fit under the date.
        title: (e.summary ?? "").trim().replace("Plastic, Metalen en Drankkartons", "PMD"), start: time(e.start), end: time(e.end), whole: !e.start.dateTime, color, calendar: id,
      }));
    }));
    // A calendar that does not answer keeps what it had.
    const old = this.#data.events;
    this.#data.events = lists.flatMap((r, i) => (r.status === "fulfilled" ? r.value : old.filter((e) => e.calendar === ids[i])));
    this.#draw();
  }

  async #loadErrors() {
    const traces = await this.#hass.callWS({ type: "trace/list", domain: "automation" });
    const names = Object.fromEntries(Object.values(this.#hass.states).filter((s) => s.entity_id.startsWith("automation.")).map((s) => [s.attributes.id, s.attributes.friendly_name]));
    this.#data.errors = [...new Set(traces.filter((t) => t.script_execution === "error" && Date.now() - Date.parse(t.timestamp.start) < DAY).map((t) => this.#automationName(names[t.item_id] ?? t.item_id)))];
    this.#draw();
  }

  // ---- Music ----

  #followPlayer() {
    const player = this.#hass.states[PLAYER];
    if (player?.state === "playing") {
      this.#song = player.attributes;
      clearTimeout(this.#stopped);
      this.#stopped = undefined;
      this.#playing = true;
      const track = `${player.attributes.media_content_id}|${player.attributes.media_title}`;
      if (track !== this.#track) {
        this.#track = track;
        this.#data.next = undefined;
        this.#loadNext(track).catch((error) => console.error("telstar:", error));
      }
    } else if (this.#playing && !this.#stopped) {
      // Between two songs the player is idle for a moment.
      this.#stopped = setTimeout(() => {
        this.#stopped = undefined;
        this.#playing = false;
        this.#track = undefined;
        this.#draw();
      }, 5000);
    }
  }

  async #loadNext(track) {
    const { response } = await this.#hass.callWS({ type: "call_service", domain: "music_assistant", service: "get_queue", target: { entity_id: PLAYER }, return_response: true });
    const item = response?.[PLAYER]?.next_item;
    if (track !== this.#track || !item) return;
    const media = item.media_item;
    this.#data.next = { title: media?.name ?? item.name, artist: (media?.artists ?? []).map((a) => a.name).join(", "), art: media?.image ?? media?.album?.image };
    this.#draw();
  }

  // ---- The model the panels draw ----

  #spans(id, active, now) {
    const spans = [];
    for (const { s, lu, lc } of this.#data.history[id] ?? []) {
      const t = (lc ?? lu) * 1e3;
      const open = spans.at(-1)?.[1] === null;
      if (s === active && !open) spans.push([t, null]);
      else if (s !== active && open) spans.at(-1)[1] = t;
    }
    return spans.map(([a, b]) => [a, b ?? Math.max(a, now)]);
  }

  #model() {
    // Whole minutes: panels that show the time would else change with every reading.
    const now = Math.floor(Date.now() / 6e4) * 6e4;
    const d = this.#data;
    const states = this.#hass.states;
    const today = midnight(now);
    const attributes = (id) => states[id]?.attributes ?? {};
    const alarmAt = Date.parse(this.#state(ALARM) ?? "");
    const alarm = alarmAt > now ? alarmAt : null;

    // Written by services.telstar-feed on endeavour; older than a quarter of an hour means it stopped.
    const feed = (id) => {
      const a = attributes(id);
      return { ...a, fresh: a.at !== undefined && now - a.at * 1e3 < 15 * 6e4 };
    };
    const taskFeed = feed("sensor.telstar_tasks");
    const serverFeed = feed("sensor.telstar_servers");
    const tasks = taskFeed.tasks?.map((t) => {
      const due = t.due?.replace(/^(\d{4})(\d\d)(\d\d)T(\d\d)(\d\d)(\d\d)Z$/, "$1-$2-$3T$4:$5:$6Z");
      return {
        name: t.description.split("\n")[0].replace(/^https?:\/\/(www\.)?(github\.com\/)?/, ""), project: t.project, tags: t.tags ?? [],
        priority: t.priority, urgency: t.urgency, started: Boolean(t.start), due: due ? Date.parse(due) : null,
      };
    });
    const dueTasks = (tasks ?? []).filter((t) => t.due).map((t) => ({ title: t.name, start: midnight(t.due), end: addDays(midnight(t.due), 1), whole: true, task: true, color: C.fg }));
    const events = [...d.events, ...dueTasks].sort((a, b) => a.start - b.start || b.whole - a.whole);

    const number = (id) => this.#number(id);
    const co2 = number(CO2);
    const out = {
      aqi: number("sensor.outdoor_air_quality_index"), pm25: number("sensor.outdoor_pm2_5"), pm10: number("sensor.outdoor_pm10"),
      no2: number("sensor.outdoor_nitrogen_dioxide"), o3: number("sensor.outdoor_ozone"),
    };

    const sleep = this.#spans(SLEEP, "on", now).filter((s) => s[1] - s[0] > HOUR).at(-1);
    const night = sleep && { start: sleep[0], end: sleep[1] };
    if (night) {
      const inside = d.temperatures.filter(([t]) => t >= night.start && t <= night.end).map((q) => q[1]);
      if (inside.length) [night.low, night.high] = [Math.min(...inside), Math.max(...inside)];
      night.co2 = this.#state("sensor.bedroom_night_co2");
      night.peak = night.co2 && attributes("sensor.bedroom_night_co2").peak;
    }

    // Between two songs the player has no attributes; the last song stays.
    const playing = this.#song;
    return {
      now, step: Math.floor(Date.now() / STEP), alarm, events, tasks, out, night,
      tasksSince: tasks && !taskFeed.fresh ? taskFeed.at * 1e3 : null,
      servers: serverFeed.fresh ? serverFeed : null,
      notes: this.#notes(now, events, number),
      weather: {
        state: this.#state("weather.home"), temperature: attributes("weather.home").temperature, feels: number("sensor.outdoor_feels_like"), gusts: number("sensor.outdoor_wind_gusts"),
        rise: Date.parse(attributes("sun.sun").next_rising), set: Date.parse(attributes("sun.sun").next_setting), alerts: this.#weatherAlerts(now, number),
      },
      forecast: d.forecast,
      power: { total: number(POWER), now: PHASES.map(number), phases: d.phases ?? [[]], low: d.low, high: d.high, days: d.days.slice(-5) },
      temperature: number(TEMPERATURE), humidity: number(HUMIDITY), absIn: number("sensor.bedroom_absolute_humidity"), absOut: number("sensor.outdoor_absolute_humidity"),
      temperatures: d.temperatures.filter(([t]) => t > now - DAY),
      air: Number.isFinite(co2)
        ? { co2, pm25: number("sensor.bedroom_air_pm2_5"), pm10: number("sensor.bedroom_air_pm10"), voc: number("sensor.bedroom_air_voc_index"), nox: number("sensor.bedroom_air_nox_index"), series: d.co2.filter(([t]) => t > now - DAY) }
        : null,
      runs: d.runs, next: this.#nextRuns(now, today, alarm),
      lanes: [
        { name: "Present", color: C.aq, spans: this.#spans(PRESENCE, "on", now) }, { name: "Lamps", color: C.ye, spans: this.#spans(LAMPS, "on", now) },
        { name: "Door", color: C.fg, spans: this.#spans(DOOR, "on", now) }, { name: "Music", color: C.pu, spans: this.#spans(PLAYER, "playing", now) },
        { name: "Runs", color: C.gr, points: d.points ?? [] },
      ],
      music: this.#playing && {
        title: playing.media_title ?? "", artist: playing.media_artist ?? "", art: playing.entity_picture && this.#hass.hassUrl(playing.entity_picture),
        duration: playing.media_duration, next: d.next,
      },
    };
  }

  // Hand-synced with wake-up-light, morning-music and end-sleep-mode-in-the-morning in automations/.
  #nextRuns(now, today, alarm) {
    const runs = [];
    if (alarm && hours(alarm) >= 4 && hours(alarm) < 11 && this.#state("device_tracker.lars_pixel_7") === "home")
      runs.push({ t: alarm - HOUR / 2, name: "Wake-up light" }, { t: alarm, name: "Morning music" });
    const end = (day) => day + 10 * HOUR;
    runs.push({ t: end(today) > now ? end(today) : end(addDays(today, 1)), name: "End sleep mode in the morning" });
    return runs.filter((r) => r.t > now && r.t - now < DAY).sort((a, b) => a.t - b.t);
  }

  #weatherAlerts(now, number) {
    const alerts = [];
    // "HH:MM,<intensity>,…", one per five minutes, where 77 is 0.1 mm an hour.
    const [first, ...rain] = (this.#state("sensor.rain_next_two_hours") ?? "").split(",");
    if (rain.length) {
      const [h, m] = first.split(":").map(Number);
      let start = midnight(now) + (h * 60 + m) * 6e4;
      if (start - now > 12 * HOUR) start -= DAY;
      if (now - start > 12 * HOUR) start += DAY;
      const at = (i) => start + i * 5 * 6e4;
      const wet = rain.map(Number).map((v, i) => [v, i]).filter(([v, i]) => v >= 77 && at(i + 1) > now).map(([, i]) => i);
      if (wet.length) {
        const from = wet[0];
        let to = from;
        while (wet.includes(to + 1)) to++;
        const end = to === rain.length - 1 ? "" : ` ${at(from) <= now ? "until" : "to"} ${hm(at(to + 1))}`;
        alerts.push([at(from) <= now ? `Rain now${end && `,${end}`}` : `Rain from ${hm(at(from))}${end}`, C.bl]);
      }
    }
    const uv = number("sensor.outdoor_uv_index");
    if (uv >= 5) alerts.push([`UV index up to ${Math.round(uv)} today`, C.or]);
    const pollen = this.#state("sensor.outdoor_pollen");
    if (pollen && pollen !== "none") alerts.push([`Much ${pollen} pollen`, C.or]);
    return alerts;
  }

  // One line under the date; more than one takes turns.
  #notes(now, events, number) {
    const notes = [];
    for (const [name, [entity, battery]] of Object.entries(WATCHED)) {
      if (entity && this.#state(entity) === undefined) notes.push([`${name} is offline`, C.or]);
      if (battery && number(battery) <= 15) notes.push([`${name} battery ${Math.round(number(battery))}%`, C.or]);
    }
    for (const name of this.#data.errors) notes.push([`Failed: ${name}`, C.or]);
    if (hours(now) >= 20 && number(PHONE) < 30 && !["charging", "full"].includes(this.#state("sensor.gos_pixel_7_battery_state"))) notes.push([`Charge your phone: ${Math.round(number(PHONE))}%`, C.or]);
    // From noon the day before until ten in the morning.
    const day = hours(now) < 10 ? midnight(now) : hours(now) >= 12 ? addDays(midnight(now), 1) : null;
    for (const e of events) if (day && e.calendar === WASTE && midnight(e.start) === day) notes.push([`${day === midnight(now) ? "Today" : "Tomorrow"}: ${e.title}`, C.bl]);
    return notes;
  }

  // ---- Drawing ----

  #draw() {
    if (this.#pending) return;
    this.#pending = true;
    // Not requestAnimationFrame: it stops while the window is out of sight.
    setTimeout(() => {
      this.#pending = false;
      if (this.isConnected) this.#render();
    }, 200);
  }

  #render() {
    const model = this.#model();
    const { cells, dots } = screen(model);
    const root = this.shadowRoot.getElementById("screen");
    while (root.childElementCount > cells.length + 1) root.lastElementChild.remove();
    while (root.childElementCount < cells.length + 1) root.append(document.createElement("div"));
    cells.forEach(({ panel, x, y, w, h, cover }, i) => {
      const html = PANELS[panel](model, w - 56, h - 44);
      const old = this.#html[i];
      if (old?.html === html && old.panel === panel && old.x === x && old.w === w) return;
      const card = root.children[i];
      card.className = "card";
      card.style.cssText = `left:${x}px;top:${y}px;width:${w}px;height:${h}px`;
      card.innerHTML = `<div>${html}</div>`;
      // Only another panel fades in, not new figures in the same one.
      if (old && old.panel !== panel) card.firstElementChild.animate({ opacity: [0, 1] }, 600);
      if (cover) this.#backdrop(card, cover);
      this.#html[i] = { html, panel, x, w };
    });
    this.#html.length = cells.length;
    const last = root.lastElementChild;
    last.className = "";
    last.style.cssText = "";
    if (this.#html.dots !== dots || !last.firstElementChild?.classList.contains("dots")) last.innerHTML = dots;
    this.#html.dots = dots;
    this.#tick();
  }

  // The cover drawn in a few pixels and stretched: a blur filter of this size is too slow for the Pi.
  #backdrop(card, url) {
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 6;
    const image = new Image();
    image.onload = () => canvas.getContext("2d").drawImage(image, 0, 0, 6, 6);
    image.src = url;
    card.prepend(canvas);
  }

  #tick() {
    const clock = this.shadowRoot.querySelector(".clock");
    if (clock && clock.textContent !== hm(Date.now())) this.#draw();
    const bar = this.shadowRoot.querySelector(".progress i");
    if (!bar) return;
    const a = this.#song;
    const position = (a.media_position ?? 0) + (Date.now() - Date.parse(a.media_position_updated_at)) / 1e3;
    bar.style.width = `${Math.max(0, Math.min(100, (position / a.media_duration) * 100))}%`;
  }
}

if (!customElements.get("telstar-screen")) customElements.define("telstar-screen", TelstarScreen);
