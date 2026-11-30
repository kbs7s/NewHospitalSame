// The week as a calendar (widgets/week_calendar.dart): a column per day,
// the hours down the side, coloured blocks (overlaps share the width) and
// a "now" line with the time on today's column.
import { h } from './ui.js';

export const calendarColor = (i) => ['var(--brand)', 'var(--success)', '#8E5BD6', 'var(--warning)', 'var(--floor)', '#D1588B'][Math.max(0, i) % 6];
const dayOf = (d) => new Date(d.getFullYear(), d.getMonth(), d.getDate());
const hm = (t) => `${String(t.getHours()).padStart(2, '0')}:${String(t.getMinutes()).padStart(2, '0')}`;

/** items: [{start, end, title, subtitle, color, badge, onClick}] */
export function weekCalendar({ start, items, dayLabels, firstHour = 6, lastHour = 22, hourHeight = 56, now = new Date() }) {
  const hours = lastHour - firstHour;
  const bodyHeight = hours * hourHeight;
  const y = (t) => (Math.min(Math.max((t.getHours() - firstHour) * 60 + t.getMinutes(), 0), hours * 60) / 60) * hourHeight;
  const today = dayOf(now).getTime();
  const days = Array.from({ length: 7 }, (_, i) => dayOf(new Date(start.getFullYear(), start.getMonth(), start.getDate() + i)));
  const nowShown = now >= days[0] && now < new Date(days[6].getTime() + 864e5) && now.getHours() >= firstHour && now.getHours() < lastHour;
  const column = (day) => {
    const list = items.filter((e) => dayOf(e.start).getTime() === day.getTime()).sort((a, b) => a.start - b.start);
    const lanes = [];
    const laneOf = new Map();
    for (const e of list) {
      let placed = false;
      for (let l = 0; l < lanes.length; l++) {
        if (!(lanes[l][lanes[l].length - 1].end > e.start)) { lanes[l].push(e); laneOf.set(e, l); placed = true; break; }
      }
      if (!placed) { lanes.push([e]); laneOf.set(e, lanes.length - 1); }
    }
    return h('div.wc-col', { style: { height: `${bodyHeight}px` } },
      Array.from({ length: hours + 1 }, (_, k) => h('div.wc-line', { style: { top: `${k * hourHeight}px` } })),
      list.map((e) => {
        const top = y(e.start) + 1;
        const height = Math.max(28, y(e.end) - y(e.start) - 2);
        return h('button.wc-block', {
          type: 'button', onclick: e.onClick,
          style: { top: `${top}px`, height: `${height}px`, insetInlineStart: `calc(4px + (100% - 8px) * ${laneOf.get(e)} / ${Math.max(1, lanes.length)})`, width: `calc((100% - 8px) / ${Math.max(1, lanes.length)} - 2px)`, '--tone': e.color },
        }, h('b.ellipsis', e.title), height >= 44 ? h('div.ellipsis', { style: { fontSize: '11.5px', opacity: 0.85 } }, `${hm(e.start)}–${hm(e.end)}${e.subtitle ? ` · ${e.subtitle}` : ''}`) : null,
        e.badge && height >= 60 ? h('span.wc-badge', e.badge) : null);
      }),
      day.getTime() === today && nowShown ? h('div.wc-now', { style: { top: `${y(now)}px` } }) : null);
  };
  const times = h('div.wc-times', { style: { height: `${bodyHeight}px` } },
    Array.from({ length: hours }, (_, k) => (!nowShown || Math.abs((now.getHours() - firstHour - k) * 60 + now.getMinutes()) > 20 ? h('div.wc-hour', { dir: 'ltr', style: { top: `${k * hourHeight + 4}px` } }, `${String(firstHour + k).padStart(2, '0')}:00`) : null)),
    nowShown ? h('div.wc-now-pill', { dir: 'ltr', style: { top: `${y(now) - 10}px` } }, hm(now)) : null);
  const scroll = h('div.wc-scroll', h('div.wc-body', times, days.map(column)));
  const el = h('div.wc',
    h('div.wc-head', h('div.wc-times-head'), days.map((d, i) => h(`div.wc-day${d.getTime() === today ? '.today' : ''}`, dayLabels[i]))),
    scroll);
  requestAnimationFrame(() => {
    let hour = now.getHours() - 1;
    items.forEach((e) => { hour = Math.min(hour, e.start.getHours()); });
    hour = Math.max(firstHour, hour);
    scroll.scrollTop = (hour - firstHour) * hourHeight;
  });
  return el;
}
