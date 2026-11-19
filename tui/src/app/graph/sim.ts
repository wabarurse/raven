import { cohesionStrength } from "../../../../shared/graph/src/cohesion";

const f = Math.fround;

export const ALPHA_DECAY = f(0.0228);
export const ALPHA_MIN = f(0.001);
export const VELOCITY_KEEP = f(0.6);
export const LINK_DISTANCE = 30;
export const THETA2 = f(0.81);
export const SETTLE_STEPS = 300;
const LEAF_POINTS = 8;
const KEY_BITS = 16;

function spread(v0: number): number {
  let v = v0 & 0xffff;
  v = (v | (v << 8)) & 0x00ff00ff;
  v = (v | (v << 4)) & 0x0f0f0f0f;
  v = (v | (v << 2)) & 0x33333333;
  return ((v | (v << 1)) & 0x55555555) >>> 0;
}

export function jiggle(seed: number): number {
  let s = (Math.imul(seed >>> 0, 0x9e3779b9) ^ 0x85ebca6b) >>> 0;
  s = (s ^ (s >>> 15)) >>> 0;
  s = Math.imul(s, 0x2c1b3c6d) >>> 0;
  s = (s ^ (s >>> 12)) >>> 0;
  const unit = f((s >>> 8) / 16_777_216);
  const offset = f(f(unit - 0.5) * f(1e-6));
  return offset === 0 ? f(1e-7) : offset;
}

class Tree {
  keys = new Uint32Array(0);
  xs = new Float32Array(0);
  ys = new Float32Array(0);
  nodes = new Uint32Array(0);
  cx: number[] = [];
  cy: number[] = [];
  value: number[] = [];
  reach: number[] = [];
  skip: number[] = [];
  first: number[] = [];
  count: number[] = [];

  build(xs: Float32Array, ys: Float32Array, strength: number, theta2: number): void {
    const n = xs.length;
    let x0 = Infinity;
    let y0 = Infinity;
    let x1 = -Infinity;
    let y1 = -Infinity;
    for (let i = 0; i < n; i++) {
      x0 = Math.min(x0, xs[i] ?? 0);
      x1 = Math.max(x1, xs[i] ?? 0);
      y0 = Math.min(y0, ys[i] ?? 0);
      y1 = Math.max(y1, ys[i] ?? 0);
    }
    const size = f(Math.max(f(x1 - x0), f(y1 - y0), f(1e-3)));
    const scale = f(((1 << KEY_BITS) - 1) / size);
    const raw = new Uint32Array(n);
    for (let i = 0; i < n; i++) {
      const qx = Math.max(0, Math.trunc(f(f((xs[i] ?? 0) - x0) * scale)));
      const qy = Math.max(0, Math.trunc(f(f((ys[i] ?? 0) - y0) * scale)));
      raw[i] = (spread(qx) | (spread(qy) << 1)) >>> 0;
    }
    const order = Array.from({ length: n }, (_, i) => i).sort((a, b) => (raw[a] ?? 0) - (raw[b] ?? 0) || a - b);
    this.keys = new Uint32Array(n);
    this.nodes = new Uint32Array(n);
    this.xs = new Float32Array(n);
    this.ys = new Float32Array(n);
    order.forEach((node, at) => {
      this.keys[at] = raw[node] ?? 0;
      this.nodes[at] = node;
      this.xs[at] = xs[node] ?? 0;
      this.ys[at] = ys[node] ?? 0;
    });
    this.cx = [];
    this.cy = [];
    this.value = [];
    this.reach = [];
    this.skip = [];
    this.first = [];
    this.count = [];
    if (n > 0) {
      this.cell(0, n, 0, size, strength, theta2);
    }
  }

  private cell(start: number, end: number, level: number, width: number, strength: number, theta2: number): number {
    const at = this.cx.length;
    const count = end - start;
    this.cx.push(0);
    this.cy.push(0);
    this.value.push(f(strength * count));
    this.reach.push(f(f(width * width) / theta2));
    this.skip.push(0);
    this.first.push(0);
    this.count.push(0);
    let sx = 0;
    let sy = 0;
    if (count <= LEAF_POINTS || level === KEY_BITS) {
      for (let i = start; i < end; i++) {
        sx += this.xs[i] ?? 0;
        sy += this.ys[i] ?? 0;
      }
      this.first[at] = start;
      this.count[at] = count;
    } else {
      const shift = 2 * (KEY_BITS - 1 - level);
      let from = start;
      for (let quadrant = 0; quadrant < 4; quadrant++) {
        let to = from;
        while (to < end && (((this.keys[to] ?? 0) >>> shift) & 3) <= quadrant) {
          to++;
        }
        if (to > from) {
          const child = this.cell(from, to, level + 1, f(width / 2), strength, theta2);
          sx += (this.cx[child] ?? 0) * (to - from);
          sy += (this.cy[child] ?? 0) * (to - from);
        }
        from = to;
      }
    }
    this.cx[at] = f(sx / count);
    this.cy[at] = f(sy / count);
    this.skip[at] = this.cx.length;
    return at;
  }

  repel(strength: number, alpha: number, seed: number, vxs: Float32Array, vys: Float32Array): void {
    const { xs, ys, cx, cy, value, reach, skip, first, count } = this;
    const cells = cx.length;
    const pull = f(strength * alpha);
    for (let me = 0; me < xs.length; me++) {
      const x = xs[me] ?? 0;
      const y = ys[me] ?? 0;
      let ax = 0;
      let ay = 0;
      let at = 0;
      while (at < cells) {
        const dx = f((cx[at] ?? 0) - x);
        const dy = f((cy[at] ?? 0) - y);
        let l = f(f(dx * dx) + f(dy * dy));
        if ((reach[at] ?? 0) < l) {
          if (l < 1) {
            l = f(Math.sqrt(l));
          }
          const w = f(f((value[at] ?? 0) * alpha) / l);
          ax = f(ax + f(dx * w));
          ay = f(ay + f(dy * w));
          at = skip[at] ?? cells;
          continue;
        }
        const from = first[at] ?? 0;
        const to = from + (count[at] ?? 0);
        at += 1;
        for (let other = from; other < to; other++) {
          if (other === me) {
            continue;
          }
          let ex = f((xs[other] ?? 0) - x);
          let ey = f((ys[other] ?? 0) - y);
          let m = f(f(ex * ex) + f(ey * ey));
          if (ex === 0) {
            ex = jiggle((seed ^ Math.imul(me, 31) ^ Math.imul(other, 0x10001)) >>> 0);
            m = f(m + f(ex * ex));
          }
          if (ey === 0) {
            ey = jiggle((seed ^ Math.imul(me, 0x10001) ^ Math.imul(other, 31) ^ 0x5555) >>> 0);
            m = f(m + f(ey * ey));
          }
          if (m < 1) {
            m = f(Math.sqrt(m));
          }
          const w = f(pull / m);
          ax = f(ax + f(ex * w));
          ay = f(ay + f(ey * w));
        }
      }
      const node = this.nodes[me] ?? 0;
      vxs[node] = f((vxs[node] ?? 0) + ax);
      vys[node] = f((vys[node] ?? 0) + ay);
    }
  }
}

export function initialPosition(index: number): [number, number] {
  const radius = 10 * Math.sqrt(0.5 + index);
  const angle = index * Math.PI * (3 - Math.sqrt(5));
  return [f(radius * Math.cos(angle)), f(radius * Math.sin(angle))];
}

export class Sim {
  xs: Float32Array;
  ys: Float32Array;
  private vxs: Float32Array;
  private vys: Float32Array;
  private links: [number, number][];
  private linkStrength: number[];
  private linkBias: number[];
  private alphaNow = 1;
  private alphaTarget = 0;
  private repelBy: number;
  private theta2 = THETA2;
  private steps = 0;
  private tree = new Tree();

  constructor(nodes: number, links: readonly [number, number][], placed: readonly ([number, number] | null)[], repel: number) {
    this.xs = new Float32Array(nodes);
    this.ys = new Float32Array(nodes);
    for (let i = 0; i < nodes; i++) {
      const known = placed[i] ?? null;
      const [x, y] = known !== null && Number.isFinite(known[0]) && Number.isFinite(known[1]) ? known : initialPosition(i);
      this.xs[i] = x;
      this.ys[i] = y;
    }
    this.links = links.filter(([a, b]) => a < nodes && b < nodes).map(([a, b]) => [a, b]);
    const degree = new Uint32Array(nodes);
    for (const [a, b] of this.links) {
      degree[a] = (degree[a] ?? 0) + 1;
      degree[b] = (degree[b] ?? 0) + 1;
    }
    const of = (n: number): number => degree[n] ?? 0;
    this.linkStrength = this.links.map(([a, b]) => f(1 / Math.min(of(a), of(b))));
    this.linkBias = this.links.map(([a, b]) => f(of(a) / (of(a) + of(b))));
    this.vxs = new Float32Array(nodes);
    this.vys = new Float32Array(nodes);
    this.repelBy = f(repel);
  }

  get length(): number {
    return this.xs.length;
  }

  alpha(): number {
    return this.alphaNow;
  }

  settled(): boolean {
    return this.alphaNow < ALPHA_MIN && this.alphaTarget < ALPHA_MIN;
  }

  reheat(): void {
    this.alphaNow = 1;
  }

  setRepel(repel: number): void {
    this.repelBy = f(repel);
  }

  setTheta(theta: number): void {
    this.theta2 = f(f(theta) * f(theta));
  }

  step(): void {
    const n = this.length;
    this.alphaNow = f(this.alphaNow + f(f(this.alphaTarget - this.alphaNow) * ALPHA_DECAY));
    this.steps = (this.steps + 1) >>> 0;
    if (n === 0) {
      return;
    }
    const alpha = this.alphaNow;
    this.linksForce(alpha);
    this.tree.build(this.xs, this.ys, -this.repelBy, this.theta2);
    this.tree.repel(-this.repelBy, alpha, this.steps, this.vxs, this.vys);
    let sx = 0;
    let sy = 0;
    for (let i = 0; i < n; i++) {
      sx += this.xs[i] ?? 0;
      sy += this.ys[i] ?? 0;
    }
    const mx = f(sx / n);
    const my = f(sy / n);
    for (let i = 0; i < n; i++) {
      this.xs[i] = f((this.xs[i] ?? 0) - mx);
      this.ys[i] = f((this.ys[i] ?? 0) - my);
    }
    const k = f(f(cohesionStrength(this.repelBy)) * alpha);
    if (Number.isFinite(k) && k !== 0) {
      for (let i = 0; i < n; i++) {
        const x = this.xs[i] ?? 0;
        const y = this.ys[i] ?? 0;
        if (x !== 0 && !Number.isNaN(x)) {
          this.vxs[i] = f((this.vxs[i] ?? 0) - f(x * k));
        }
        if (y !== 0 && !Number.isNaN(y)) {
          this.vys[i] = f((this.vys[i] ?? 0) - f(y * k));
        }
      }
    }
    for (let i = 0; i < n; i++) {
      this.vxs[i] = f((this.vxs[i] ?? 0) * VELOCITY_KEEP);
      this.xs[i] = f((this.xs[i] ?? 0) + (this.vxs[i] ?? 0));
      this.vys[i] = f((this.vys[i] ?? 0) * VELOCITY_KEEP);
      this.ys[i] = f((this.ys[i] ?? 0) + (this.vys[i] ?? 0));
    }
  }

  settle(limit: number): number {
    let taken = 0;
    while (taken < limit && !this.settled()) {
      this.step();
      taken += 1;
    }
    return taken;
  }

  private linksForce(alpha: number): void {
    const { xs, ys, vxs, vys } = this;
    this.links.forEach(([s, t], index) => {
      let x = f(f(f((xs[t] ?? 0) + (vxs[t] ?? 0)) - (xs[s] ?? 0)) - (vxs[s] ?? 0));
      let y = f(f(f((ys[t] ?? 0) + (vys[t] ?? 0)) - (ys[s] ?? 0)) - (vys[s] ?? 0));
      if (x === 0) {
        x = jiggle((this.steps ^ Math.imul(index, 0x10001)) >>> 0);
      }
      if (y === 0) {
        y = jiggle((this.steps ^ Math.imul(index, 0x10001) ^ 0x5555) >>> 0);
      }
      const length = f(Math.sqrt(f(f(x * x) + f(y * y))));
      const pull = f(f(f(f(length - LINK_DISTANCE) / length) * alpha) * (this.linkStrength[index] ?? 0));
      x = f(x * pull);
      y = f(y * pull);
      const bias = this.linkBias[index] ?? 0;
      vxs[t] = f((vxs[t] ?? 0) - f(x * bias));
      vys[t] = f((vys[t] ?? 0) - f(y * bias));
      vxs[s] = f((vxs[s] ?? 0) + f(x * f(1 - bias)));
      vys[s] = f((vys[s] ?? 0) + f(y * f(1 - bias)));
    });
  }
}
