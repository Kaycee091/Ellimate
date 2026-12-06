// One single-series growth line (users OR apartments; never two scales on
// one chart). 2px line, light area, recessive grid, hover crosshair and
// tooltip (also by keyboard), and a table view of the same numbers.
import { areaPath, linePath, nearestIndex, niceTicks, project, type Plot } from "../lib/chart";
import { formatDate } from "../lib/format";
import { h, svgEl } from "../ui";

export interface Series {
  title: string;
  unit: string; // "users", "apartments"
  color: string;
  days: { day: string; total: number; added: number }[];
}

export function lineChart(s: Series) {
  const plot: Plot = { width: 480, height: 210, left: 40, right: 12, top: 14, bottom: 30 };
  const values = s.days.map((d) => d.total);
  const max = Math.max(1, ...values);
  const ticks = niceTicks(max);
  const yMax = ticks[ticks.length - 1];
  const pts = project(values, yMax, plot);
  const baseline = plot.height - plot.bottom;

  const svg = svgEl("svg", {
    viewBox: `0 0 ${plot.width} ${plot.height}`,
    class: "chart-svg",
    role: "img",
    "aria-label": `${s.title}: ${values[values.length - 1] ?? 0} ${s.unit} now`,
    tabindex: 0,
  });

  for (const t of ticks) {
    const y = plot.top + (plot.height - plot.top - plot.bottom) * (1 - t / yMax);
    svg.append(svgEl("line", { x1: plot.left, x2: plot.width - plot.right, y1: y, y2: y, class: "grid" }));
    const label = svgEl("text", { x: plot.left - 8, y: y + 4, class: "axis-label", "text-anchor": "end" });
    label.textContent = t.toLocaleString("en-US");
    svg.append(label);
  }
  // First, middle and last day on the x axis.
  const xIdx = [...new Set([0, Math.floor((pts.length - 1) / 2), pts.length - 1])];
  for (const i of xIdx) {
    if (!pts[i]) continue;
    const anchor = i === 0 ? "start" : i === pts.length - 1 ? "end" : "middle";
    const label = svgEl("text", { x: pts[i].x, y: plot.height - 8, class: "axis-label", "text-anchor": anchor });
    label.textContent = formatDate(s.days[i].day);
    svg.append(label);
  }

  svg.append(svgEl("path", { d: areaPath(pts, baseline), fill: s.color, "fill-opacity": 0.12 }));
  svg.append(svgEl("path", {
    d: linePath(pts), fill: "none", stroke: s.color, "stroke-width": 2,
    "stroke-linejoin": "round", "stroke-linecap": "round",
  }));
  const last = pts[pts.length - 1];
  if (last) {
    svg.append(svgEl("circle", { cx: last.x, cy: last.y, r: 4, fill: s.color, stroke: "#fff", "stroke-width": 2 }));
  }

  // Hover / keyboard layer.
  const cross = svgEl("line", { y1: plot.top, y2: baseline, class: "crosshair", visibility: "hidden" });
  const dot = svgEl("circle", { r: 5, fill: s.color, stroke: "#fff", "stroke-width": 2, visibility: "hidden" });
  svg.append(cross, dot);
  const tip = h("div", { class: "chart-tip", role: "status", "aria-live": "polite", hidden: true });

  let current = -1;
  const show = (i: number) => {
    const p = pts[i];
    const d = s.days[i];
    if (!p || !d) return;
    current = i;
    for (const el of [cross, dot]) el.setAttribute("visibility", "visible");
    cross.setAttribute("x1", String(p.x));
    cross.setAttribute("x2", String(p.x));
    dot.setAttribute("cx", String(p.x));
    dot.setAttribute("cy", String(p.y));
    tip.replaceChildren(
      h("strong", {}, formatDate(d.day)),
      h("span", {}, `${d.total.toLocaleString("en-US")} ${s.unit}`),
      h("span", { class: "muted" }, `+${d.added} that day`),
    );
    tip.hidden = false;
    const pct = (p.x / plot.width) * 100;
    tip.style.left = `${Math.min(80, Math.max(8, pct))}%`;
  };
  const hide = () => {
    current = -1;
    for (const el of [cross, dot]) el.setAttribute("visibility", "hidden");
    tip.hidden = true;
  };
  svg.addEventListener("pointermove", (e) => {
    const r = svg.getBoundingClientRect();
    const x = ((e.clientX - r.left) / r.width) * plot.width;
    show(nearestIndex(pts, x));
  });
  svg.addEventListener("pointerleave", hide);
  svg.addEventListener("blur", hide);
  svg.addEventListener("keydown", (e) => {
    if (e.key === "ArrowLeft" || e.key === "ArrowRight") {
      e.preventDefault();
      const start = current < 0 ? pts.length - 1 : current;
      show(Math.min(pts.length - 1, Math.max(0, start + (e.key === "ArrowRight" ? 1 : -1))));
    } else if (e.key === "Escape") {
      hide();
    }
  });

  const table = h("details", { class: "chart-table" },
    h("summary", {}, "Show as table"),
    h("div", { class: "table-scroll" },
      h("table", {},
        h("thead", {}, h("tr", {}, h("th", {}, "Day"), h("th", { class: "num" }, `New ${s.unit}`), h("th", { class: "num" }, "Total"))),
        h("tbody", {}, ...[...s.days].reverse().map((d) =>
          h("tr", {}, h("td", {}, formatDate(d.day)), h("td", { class: "num" }, d.added), h("td", { class: "num" }, d.total)))))));

  const now = values[values.length - 1] ?? 0;
  const added = s.days.reduce((a, d) => a + d.added, 0);
  return h("section", { class: "card chart-card" },
    h("div", { class: "card-head" },
      h("h3", {}, s.title),
      h("span", { class: "muted" }, `${now.toLocaleString("en-US")} now · +${added} in ${s.days.length} days`)),
    h("div", { class: "chart-wrap" }, svg, tip),
    table);
}
