// Geometry for the small growth line charts (pure; unit-tested).

export interface Pt {
  x: number;
  y: number;
}

/** Round-number axis ticks from 0 to at least [max]. */
export function niceTicks(max: number, count = 4): number[] {
  if (!Number.isFinite(max) || max <= 0) return [0, 1];
  const raw = max / count;
  const mag = 10 ** Math.floor(Math.log10(raw));
  const step = [1, 2, 5, 10].map((m) => m * mag).find((s) => s >= raw) ?? raw;
  const stepInt = Math.max(1, Math.ceil(step));
  const ticks: number[] = [];
  for (let v = 0; v < max + stepInt; v += stepInt) {
    ticks.push(v);
    if (v >= max) break;
  }
  return ticks;
}

export interface Plot {
  width: number;
  height: number;
  left: number;
  right: number;
  top: number;
  bottom: number;
}

/** Points of [values] inside [plot], y from 0 to [yMax]. */
export function project(values: number[], yMax: number, plot: Plot): Pt[] {
  const w = plot.width - plot.left - plot.right;
  const h = plot.height - plot.top - plot.bottom;
  const n = values.length;
  return values.map((v, i) => ({
    x: plot.left + (n <= 1 ? w / 2 : (i * w) / (n - 1)),
    y: plot.top + h - (yMax <= 0 ? 0 : (v / yMax) * h),
  }));
}

export function linePath(points: Pt[]): string {
  return points.map((p, i) => `${i === 0 ? "M" : "L"}${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(" ");
}

/** Closed area under the line down to the baseline. */
export function areaPath(points: Pt[], baseline: number): string {
  if (points.length === 0) return "";
  const first = points[0];
  const last = points[points.length - 1];
  return `${linePath(points)} L${last.x.toFixed(1)},${baseline.toFixed(1)} L${first.x.toFixed(1)},${baseline.toFixed(1)} Z`;
}

/** Index of the point nearest to x (for the hover crosshair). */
export function nearestIndex(points: Pt[], x: number): number {
  let best = 0;
  let bestD = Infinity;
  points.forEach((p, i) => {
    const d = Math.abs(p.x - x);
    if (d < bestD) {
      bestD = d;
      best = i;
    }
  });
  return best;
}
