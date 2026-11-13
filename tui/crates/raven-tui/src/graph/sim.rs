//! The force simulation (G2): what d3-force does for the desktop's graph, over flat `f32`
//! arrays.
//!
//! One [`Sim::step`] is one d3 tick with the forces `force-graph` registers and
//! `ForceGraph.svelte` configures, in d3's order: the link springs, the many-body repel
//! (`-repel`), the centring translation, then the cohesion gravity — `raven_core`'s
//! [`apply_cohesion`], the port of `shared/graph/src/cohesion.ts` — and the velocity step.
//! `tui/golden/graphSim.ts` runs the real d3 simulation; the tests at the bottom compare.
//!
//! The repel is the expensive force. It is summed over a quadtree (Barnes–Hut, θ² = 0.81 as in
//! d3): the points are sorted along a Z-order curve, the cells are laid out in the order a
//! depth-first walk meets them, and each carries the index of the cell after its subtree — so
//! the walk for one point is a single forward scan of one array, with no stack. The tree's
//! arrays are kept between steps; a step allocates nothing.

use raven_core::graph::{apply_cohesion, cohesion_strength};

/// `d3AlphaDecay` in force-graph: alpha falls below [`ALPHA_MIN`] on the 300th step.
pub const ALPHA_DECAY: f32 = 0.0228;
/// d3's `alphaMin`: where a simulation counts as settled.
pub const ALPHA_MIN: f32 = 0.001;
/// What a velocity keeps each step (`1 - d3VelocityDecay`).
pub const VELOCITY_KEEP: f32 = 0.6;
/// `forceLink().distance()`'s default.
pub const LINK_DISTANCE: f32 = 30.0;
/// `forceManyBody().theta()`'s default, squared.
pub const THETA2: f32 = 0.81;
/// Steps from alpha 1 to settled.
pub const SETTLE_STEPS: usize = 300;
/// From this many nodes on, the repel is summed on several threads.
pub const PARALLEL_FROM: usize = 5001;

/// Points a leaf cell holds before it is split. d3 splits down to single points; a few per
/// leaf is the same sum (they are added one by one) over a shallower tree.
const LEAF_POINTS: usize = 8;
/// Bits per axis of the Z-order key; the tree is at most this deep.
const KEY_BITS: u32 = 16;

#[derive(Clone, Copy, Debug, Default)]
struct Cell {
    /// The centre of mass of the points inside.
    x: f32,
    y: f32,
    /// The summed strength of the points inside.
    value: f32,
    /// The cell's width squared over θ²: farther than this (squared), the cell acts as one point.
    reach: f32,
    /// The cell after this one's subtree.
    skip: u32,
    /// A leaf's points, as a range of the sorted arrays; `count` is zero for an inner cell.
    first: u32,
    count: u32,
}

/// The quadtree of one step, and the points in Z order.
#[derive(Default)]
struct Tree {
    keys: Vec<u64>,
    /// The points' positions, in key order.
    xs: Vec<f32>,
    ys: Vec<f32>,
    /// Which node each sorted point is.
    nodes: Vec<u32>,
    cells: Vec<Cell>,
    /// What the repel adds to each sorted point's velocity.
    fx: Vec<f32>,
    fy: Vec<f32>,
}

/// Spreads the low 16 bits of `v` over the even bits.
fn spread(v: u32) -> u32 {
    let mut v = v & 0xffff;
    v = (v | (v << 8)) & 0x00ff_00ff;
    v = (v | (v << 4)) & 0x0f0f_0f0f;
    v = (v | (v << 2)) & 0x3333_3333;
    (v | (v << 1)) & 0x5555_5555
}

/// d3's `jiggle`: a tiny offset for two points in one place, so they have a direction to part
/// in. Made from a counter instead of d3's shared generator, so the threads need not share one.
fn jiggle(seed: u32) -> f32 {
    let mut s = seed.wrapping_mul(0x9e37_79b9) ^ 0x85eb_ca6b;
    s ^= s >> 15;
    s = s.wrapping_mul(0x2c1b_3c6d);
    s ^= s >> 12;
    let unit = (s >> 8) as f32 / 16_777_216.0;
    let offset = (unit - 0.5) * 1e-6;
    if offset == 0.0 { 1e-7 } else { offset }
}

impl Tree {
    fn build(&mut self, xs: &[f32], ys: &[f32], strength: f32, theta2: f32) {
        let n = xs.len();
        let (mut x0, mut y0, mut x1, mut y1) =
            (f32::INFINITY, f32::INFINITY, f32::NEG_INFINITY, f32::NEG_INFINITY);
        for i in 0..n {
            x0 = x0.min(xs[i]);
            x1 = x1.max(xs[i]);
            y0 = y0.min(ys[i]);
            y1 = y1.max(ys[i]);
        }
        let size = (x1 - x0).max(y1 - y0).max(1e-3);
        let scale = ((1u32 << KEY_BITS) - 1) as f32 / size;
        self.keys.clear();
        self.keys.extend((0..n).map(|i| {
            // A position that is not a number sorts first and stays out of everyone's way.
            let qx = ((xs[i] - x0) * scale) as u32;
            let qy = ((ys[i] - y0) * scale) as u32;
            let key = spread(qx) | (spread(qy) << 1);
            (u64::from(key) << 32) | i as u64
        }));
        self.keys.sort_unstable();
        self.nodes.clear();
        self.xs.clear();
        self.ys.clear();
        for &key in &self.keys {
            let node = key as u32;
            self.nodes.push(node);
            self.xs.push(xs[node as usize]);
            self.ys.push(ys[node as usize]);
        }
        self.cells.clear();
        if n > 0 {
            self.cell(0, n, 0, size, strength, theta2);
        }
        self.fx.clear();
        self.fx.resize(n, 0.0);
        self.fy.clear();
        self.fy.resize(n, 0.0);
    }

    /// Adds the cell of the sorted points `start..end`, whose keys agree above `level`, and
    /// everything under it. Returns its place.
    fn cell(
        &mut self,
        start: usize,
        end: usize,
        level: u32,
        width: f32,
        strength: f32,
        theta2: f32,
    ) -> usize {
        let at = self.cells.len();
        let count = end - start;
        self.cells.push(Cell {
            reach: width * width / theta2,
            value: strength * count as f32,
            ..Cell::default()
        });
        let (mut sx, mut sy) = (0.0f64, 0.0f64);
        if count <= LEAF_POINTS || level == KEY_BITS {
            for i in start..end {
                sx += f64::from(self.xs[i]);
                sy += f64::from(self.ys[i]);
            }
            self.cells[at].first = start as u32;
            self.cells[at].count = count as u32;
        } else {
            let shift = 32 + 2 * (KEY_BITS - 1 - level);
            let mut from = start;
            for quadrant in 0..4u64 {
                let to = from + self.keys[from..end].partition_point(|key| (key >> shift) & 3 <= quadrant);
                if to > from {
                    let child = self.cell(from, to, level + 1, width / 2.0, strength, theta2);
                    let weight = (to - from) as f64;
                    sx += f64::from(self.cells[child].x) * weight;
                    sy += f64::from(self.cells[child].y) * weight;
                }
                from = to;
            }
        }
        let skip = self.cells.len() as u32;
        let cell = &mut self.cells[at];
        cell.x = (sx / count as f64) as f32;
        cell.y = (sy / count as f64) as f32;
        cell.skip = skip;
        at
    }
}

/// The repel on the sorted points `from..from + fx.len()`: d3's `apply`, for each of them.
fn repel(tree: &Tree, from: usize, fx: &mut [f32], fy: &mut [f32], strength: f32, alpha: f32, seed: u32) {
    let cells = &tree.cells[..];
    let (xs, ys) = (&tree.xs[..], &tree.ys[..]);
    let pull = strength * alpha;
    for (offset, (fx, fy)) in fx.iter_mut().zip(fy.iter_mut()).enumerate() {
        let me = from + offset;
        let (x, y) = (xs[me], ys[me]);
        let (mut ax, mut ay) = (0.0f32, 0.0f32);
        let mut at = 0;
        while at < cells.len() {
            let cell = &cells[at];
            let (dx, dy) = (cell.x - x, cell.y - y);
            let mut l = dx * dx + dy * dy;
            if cell.reach < l {
                // Far enough: the whole cell as one point at its centre of mass.
                if l < 1.0 {
                    l = l.sqrt();
                }
                let w = cell.value * alpha / l;
                ax += dx * w;
                ay += dy * w;
                at = cell.skip as usize;
                continue;
            }
            at += 1;
            let (first, count) = (cell.first as usize, cell.count as usize);
            for other in first..first + count {
                if other == me {
                    continue;
                }
                let (mut dx, mut dy) = (xs[other] - x, ys[other] - y);
                let mut l = dx * dx + dy * dy;
                // Two points in one place get a direction; very close ones a limited force.
                if dx == 0.0 {
                    dx = jiggle(seed ^ (me as u32).wrapping_mul(31) ^ (other as u32).wrapping_mul(0x1_0001));
                    l += dx * dx;
                }
                if dy == 0.0 {
                    dy = jiggle(
                        seed ^ (me as u32).wrapping_mul(0x1_0001) ^ (other as u32).wrapping_mul(31) ^ 0x5555,
                    );
                    l += dy * dy;
                }
                if l < 1.0 {
                    l = l.sqrt();
                }
                let w = pull / l;
                ax += dx * w;
                ay += dy * w;
            }
        }
        *fx = ax;
        *fy = ay;
    }
}

/// A graph being laid out: positions and velocities by node, and the links between them.
pub struct Sim {
    pub xs: Vec<f32>,
    pub ys: Vec<f32>,
    vxs: Vec<f32>,
    vys: Vec<f32>,
    /// `[source, target]`, as d3 orders a link's ends.
    links: Vec<[u32; 2]>,
    /// `1 / min(degree(source), degree(target))`, d3's default link strength.
    link_strength: Vec<f32>,
    /// The share of a link's pull its target takes: `degree(source) / (degree(source) + degree(target))`.
    link_bias: Vec<f32>,
    alpha: f32,
    alpha_target: f32,
    repel: f32,
    theta2: f32,
    /// A node held in place (it is being dragged): d3's `fx` / `fy`.
    pinned: Option<(usize, f32, f32)>,
    steps: u32,
    threads: usize,
    tree: Tree,
}

/// Where d3 puts node `index` before the first tick: a sunflower spiral.
pub fn initial_position(index: usize) -> (f32, f32) {
    let radius = 10.0 * (0.5 + index as f64).sqrt();
    let angle = index as f64 * std::f64::consts::PI * (3.0 - 5f64.sqrt());
    ((radius * angle.cos()) as f32, (radius * angle.sin()) as f32)
}

impl Sim {
    /// A simulation of `nodes` nodes at alpha 1. `links` are `[source, target]` node indices
    /// (a link to a node that is not there is dropped). `placed` gives a node the position it
    /// had before; the others start on d3's spiral.
    pub fn new(nodes: usize, links: &[[u32; 2]], placed: &[Option<(f32, f32)>], repel: f32) -> Self {
        let mut xs = Vec::with_capacity(nodes);
        let mut ys = Vec::with_capacity(nodes);
        for index in 0..nodes {
            let known = placed.get(index).copied().flatten().filter(|(x, y)| x.is_finite() && y.is_finite());
            let (x, y) = known.unwrap_or_else(|| initial_position(index));
            xs.push(x);
            ys.push(y);
        }
        let links: Vec<[u32; 2]> =
            links.iter().copied().filter(|[a, b]| (*a as usize) < nodes && (*b as usize) < nodes).collect();
        let mut degree = vec![0u32; nodes];
        for [a, b] in &links {
            degree[*a as usize] += 1;
            degree[*b as usize] += 1;
        }
        let of = |node: u32| degree[node as usize] as f32;
        let link_strength = links.iter().map(|[a, b]| 1.0 / of(*a).min(of(*b))).collect();
        let link_bias = links.iter().map(|[a, b]| of(*a) / (of(*a) + of(*b))).collect();
        let threads = std::thread::available_parallelism().map_or(1, |n| n.get()).min(8);
        Self {
            xs,
            ys,
            vxs: vec![0.0; nodes],
            vys: vec![0.0; nodes],
            links,
            link_strength,
            link_bias,
            alpha: 1.0,
            alpha_target: 0.0,
            repel,
            theta2: THETA2,
            pinned: None,
            steps: 0,
            threads,
            tree: Tree::default(),
        }
    }

    pub fn len(&self) -> usize {
        self.xs.len()
    }

    pub fn is_empty(&self) -> bool {
        self.xs.is_empty()
    }

    pub fn alpha(&self) -> f32 {
        self.alpha
    }

    /// Nothing moves any more worth a frame: alpha has decayed and nothing holds it up.
    pub fn settled(&self) -> bool {
        self.alpha < ALPHA_MIN && self.alpha_target < ALPHA_MIN
    }

    /// `d3ReheatSimulation`: the layout moves again from where it is.
    pub fn reheat(&mut self) {
        self.alpha = 1.0;
    }

    /// The repulsion slider. The cohesion gravity follows it.
    pub fn set_repel(&mut self, repel: f32) {
        self.repel = repel;
    }

    /// θ for the repel; `0` sums every pair (the golden cases).
    pub fn set_theta(&mut self, theta: f32) {
        self.theta2 = theta * theta;
    }

    /// How many threads sum the repel from [`PARALLEL_FROM`] nodes on.
    pub fn set_threads(&mut self, threads: usize) {
        self.threads = threads.max(1);
    }

    /// Holds a node where the pointer is and keeps the layout warm around it (force-graph's
    /// drag: `fx`/`fy` and an alpha target of 0.3).
    pub fn pin(&mut self, node: usize, x: f32, y: f32) {
        if node < self.len() {
            self.pinned = Some((node, x, y));
            self.alpha_target = 0.3;
        }
    }

    /// A node is being dragged: the layout stays warm and never settles.
    pub fn held(&self) -> bool {
        self.pinned.is_some()
    }

    /// Lets the dragged node go and reheats, as `onNodeDragEnd` does.
    pub fn release(&mut self) {
        self.pinned = None;
        self.alpha_target = 0.0;
        self.reheat();
    }

    /// One tick of the simulation.
    pub fn step(&mut self) {
        let n = self.len();
        self.alpha += (self.alpha_target - self.alpha) * ALPHA_DECAY;
        self.steps = self.steps.wrapping_add(1);
        if n == 0 {
            return;
        }
        let alpha = self.alpha;
        self.links_force(alpha);
        self.charge(alpha);
        // forceCenter, strength 1: the centroid goes to the origin; positions move, not velocities.
        let (mut sx, mut sy) = (0.0f64, 0.0f64);
        for i in 0..n {
            sx += f64::from(self.xs[i]);
            sy += f64::from(self.ys[i]);
        }
        let (sx, sy) = ((sx / n as f64) as f32, (sy / n as f64) as f32);
        for i in 0..n {
            self.xs[i] -= sx;
            self.ys[i] -= sy;
        }
        apply_cohesion(
            cohesion_strength(f64::from(self.repel)) as f32,
            alpha,
            &self.xs,
            &self.ys,
            &mut self.vxs,
            &mut self.vys,
        );
        for i in 0..n {
            self.vxs[i] *= VELOCITY_KEEP;
            self.xs[i] += self.vxs[i];
            self.vys[i] *= VELOCITY_KEEP;
            self.ys[i] += self.vys[i];
        }
        if let Some((node, x, y)) = self.pinned {
            (self.xs[node], self.ys[node]) = (x, y);
            (self.vxs[node], self.vys[node]) = (0.0, 0.0);
        }
    }

    /// Steps until settled, at most `limit` times. Returns the steps taken.
    pub fn settle(&mut self, limit: usize) -> usize {
        let mut taken = 0;
        while taken < limit && !self.settled() {
            self.step();
            taken += 1;
        }
        taken
    }

    /// d3's link force: each spring in turn, reading the velocities the ones before it left.
    fn links_force(&mut self, alpha: f32) {
        for (index, [source, target]) in self.links.iter().enumerate() {
            let (s, t) = (*source as usize, *target as usize);
            let mut x = self.xs[t] + self.vxs[t] - self.xs[s] - self.vxs[s];
            let mut y = self.ys[t] + self.vys[t] - self.ys[s] - self.vys[s];
            if x == 0.0 {
                x = jiggle(self.steps ^ (index as u32).wrapping_mul(0x1_0001));
            }
            if y == 0.0 {
                y = jiggle(self.steps ^ (index as u32).wrapping_mul(0x1_0001) ^ 0x5555);
            }
            let length = (x * x + y * y).sqrt();
            let pull = (length - LINK_DISTANCE) / length * alpha * self.link_strength[index];
            x *= pull;
            y *= pull;
            let bias = self.link_bias[index];
            self.vxs[t] -= x * bias;
            self.vys[t] -= y * bias;
            self.vxs[s] += x * (1.0 - bias);
            self.vys[s] += y * (1.0 - bias);
        }
    }

    /// d3's many-body force with strength `-repel`.
    fn charge(&mut self, alpha: f32) {
        let n = self.len();
        let strength = -self.repel;
        self.tree.build(&self.xs, &self.ys, strength, self.theta2);
        let mut fx = std::mem::take(&mut self.tree.fx);
        let mut fy = std::mem::take(&mut self.tree.fy);
        let (tree, seed) = (&self.tree, self.steps);
        if n >= PARALLEL_FROM && self.threads > 1 {
            let chunk = n.div_ceil(self.threads);
            std::thread::scope(|scope| {
                for (index, (fx, fy)) in fx.chunks_mut(chunk).zip(fy.chunks_mut(chunk)).enumerate() {
                    // Named like the graph thread, which answers for a panic in them.
                    let work = move || repel(tree, index * chunk, fx, fy, strength, alpha, seed);
                    let thread = std::thread::Builder::new().name(super::worker::THREAD.to_owned());
                    thread.spawn_scoped(scope, work).expect("a thread for the repel starts");
                }
            });
        } else {
            repel(tree, 0, &mut fx, &mut fy, strength, alpha, seed);
        }
        for (sorted, node) in self.tree.nodes.iter().enumerate() {
            self.vxs[*node as usize] += fx[sorted];
            self.vys[*node as usize] += fy[sorted];
        }
        self.tree.fx = fx;
        self.tree.fy = fy;
    }
}

#[cfg(test)]
mod tests {
    use serde_json::Value;

    use super::*;

    fn golden() -> Value {
        serde_json::from_str(include_str!("../../../../golden/expected/graphSim.json"))
            .expect("golden parses")
    }

    fn links_of(case: &Value) -> Vec<[u32; 2]> {
        let links = case["links"].as_array().expect("links");
        links
            .iter()
            .map(|link| [link[0].as_u64().unwrap() as u32, link[1].as_u64().unwrap() as u32])
            .collect()
    }

    fn sim_of(case: &Value) -> Sim {
        let nodes = case["nodes"].as_u64().expect("nodes") as usize;
        let mut sim = Sim::new(nodes, &links_of(case), &[], case["repel"].as_f64().expect("repel") as f32);
        sim.set_theta(case["theta"].as_f64().expect("theta") as f32);
        sim
    }

    fn number(value: &Value) -> f32 {
        value.as_f64().expect("a number") as f32
    }

    /// What `shape` in graphSim.ts measures: the farthest node, the radius of gyration, the
    /// mean link length.
    fn shape(sim: &Sim, links: &[[u32; 2]]) -> (f32, f32, f32) {
        let (mut radius, mut spread) = (0f32, 0f32);
        for i in 0..sim.len() {
            let r = sim.xs[i].hypot(sim.ys[i]);
            radius = radius.max(r);
            spread += r * r;
        }
        let length: f32 = links
            .iter()
            .map(|[a, b]| {
                let (a, b) = (*a as usize, *b as usize);
                (sim.xs[a] - sim.xs[b]).hypot(sim.ys[a] - sim.ys[b])
            })
            .sum();
        let mean = if links.is_empty() { 0.0 } else { length / links.len() as f32 };
        (radius, (spread / sim.len().max(1) as f32).sqrt(), mean)
    }

    #[test]
    fn the_constants_are_the_desktops() {
        let golden = golden();
        assert_eq!(number(&golden["alphaDecay"]), ALPHA_DECAY);
        assert_eq!(1.0 - number(&golden["velocityDecay"]), VELOCITY_KEEP);
        let mut alpha = 1.0f32;
        for _ in 0..SETTLE_STEPS {
            alpha -= alpha * ALPHA_DECAY;
        }
        assert!(alpha < ALPHA_MIN, "{SETTLE_STEPS} steps settle: {alpha}");
    }

    #[test]
    fn nodes_start_on_d3s_spiral() {
        let golden = golden();
        for case in golden["cases"].as_array().expect("cases") {
            let sim = sim_of(case);
            for (index, start) in case["start"].as_array().expect("start").iter().enumerate() {
                assert!((sim.xs[index] - number(&start[0])).abs() < 1e-3, "{}: x of {index}", case["name"]);
                assert!((sim.ys[index] - number(&start[1])).abs() < 1e-3, "{}: y of {index}", case["name"]);
            }
        }
    }

    /// With every pair summed (θ = 0) the layout is d3's, tick for tick, to what `f32` keeps.
    #[test]
    fn every_pair_summed_the_positions_are_d3s() {
        let golden = golden();
        let mut compared = 0;
        for case in golden["cases"].as_array().expect("cases") {
            if case["theta"].as_f64() != Some(0.0) {
                continue;
            }
            let name = case["name"].as_str().expect("name");
            let mut sim = sim_of(case);
            let mut done = 0;
            for frame in case["frames"].as_array().expect("frames") {
                let tick = frame["tick"].as_u64().expect("tick") as usize;
                for _ in done..tick {
                    sim.step();
                }
                done = tick;
                assert!((sim.alpha() - number(&frame["alpha"])).abs() < 1e-5, "{name}: alpha at {tick}");
                // Rounding grows with the ticks; a layout 100 to 250 units across still agrees
                // to a twentieth of a unit after 300 of them.
                let tolerance = if tick <= 10 { 0.005 } else { 0.05 };
                for (index, expected) in frame["positions"].as_array().expect("positions").iter().enumerate()
                {
                    let (x, y) = (number(&expected[0]), number(&expected[1]));
                    assert!(
                        (sim.xs[index] - x).abs() <= tolerance && (sim.ys[index] - y).abs() <= tolerance,
                        "{name}: node {index} at tick {tick} is ({}, {}), d3 has ({x}, {y})",
                        sim.xs[index],
                        sim.ys[index],
                    );
                    compared += 1;
                }
            }
        }
        assert!(compared > 300, "{compared} positions compared");
    }

    /// With the quadtree (θ = 0.9, as shipped) the two trees cut space differently, so single
    /// positions drift; the settled layout has d3's size and link lengths.
    #[test]
    fn with_barnes_hut_the_settled_shape_is_d3s() {
        let golden = golden();
        let mut compared = 0;
        for case in golden["cases"].as_array().expect("cases") {
            let name = case["name"].as_str().expect("name");
            let links = links_of(case);
            let mut sim = sim_of(case);
            sim.set_theta(0.9);
            let frame = case["frames"].as_array().expect("frames").last().expect("a frame");
            for _ in 0..frame["tick"].as_u64().expect("tick") {
                sim.step();
            }
            let (radius, gyration, link_length) = shape(&sim, &links);
            for (what, actual, key) in [
                ("radius", radius, "radius"),
                ("gyration", gyration, "gyration"),
                ("link length", link_length, "linkLength"),
            ] {
                let expected = number(&frame["shape"][key]);
                let slack = if what == "radius" { 0.15 } else { 0.08 };
                assert!(
                    (actual - expected).abs() <= expected * slack + 0.05,
                    "{name}: {what} is {actual}, d3 has {expected}"
                );
            }
            assert!(sim.xs.iter().chain(&sim.ys).all(|v| v.is_finite()), "{name}: every position is finite");
            compared += 1;
        }
        assert!(compared >= 11);
    }

    #[test]
    fn the_quadtree_sums_nearly_what_the_pairs_sum() {
        // One step from the same start — the most violent one, off the dense spiral — with and
        // without the approximation: within a fiftieth of the layout's size, and not equal.
        let links: Vec<[u32; 2]> = (1..400u32).map(|i| [i, i / 3]).collect();
        let mut exact = Sim::new(400, &links, &[], 240.0);
        exact.set_theta(0.0);
        let mut tree = Sim::new(400, &links, &[], 240.0);
        exact.step();
        tree.step();
        let worst =
            (0..400).map(|i| (exact.xs[i] - tree.xs[i]).hypot(exact.ys[i] - tree.ys[i])).fold(0f32, f32::max);
        let size = exact.xs.iter().chain(&exact.ys).fold(0f32, |most, v| most.max(v.abs()));
        assert!(worst < size / 50.0, "the approximation moved a node by {worst} in a layout of {size}");
        assert!(worst > 0.0);
    }

    #[test]
    fn several_threads_sum_the_same_repel() {
        let links: Vec<[u32; 2]> = (1..6000u32).map(|i| [i, i / 2]).collect();
        let mut one = Sim::new(6000, &links, &[], 240.0);
        one.set_threads(1);
        let mut many = Sim::new(6000, &links, &[], 240.0);
        many.set_threads(4);
        for _ in 0..3 {
            one.step();
            many.step();
        }
        assert_eq!(one.xs, many.xs);
        assert_eq!(one.ys, many.ys);
    }

    #[test]
    fn nodes_in_one_place_part_and_stay_finite() {
        let placed = vec![Some((0.0, 0.0)); 50];
        let mut sim = Sim::new(50, &[[0, 1], [1, 2]], &placed, 240.0);
        sim.settle(SETTLE_STEPS);
        assert!(sim.settled());
        assert!(sim.xs.iter().chain(&sim.ys).all(|v| v.is_finite()));
        let mut apart = 0;
        for i in 1..50 {
            if (sim.xs[i] - sim.xs[0]).hypot(sim.ys[i] - sim.ys[0]) > 1.0 {
                apart += 1;
            }
        }
        assert_eq!(apart, 49);
    }

    #[test]
    fn a_pinned_node_stays_and_release_reheats() {
        let mut sim = Sim::new(10, &[[0, 1], [1, 2]], &[], 240.0);
        sim.settle(SETTLE_STEPS);
        assert!(sim.settled());
        sim.pin(1, 500.0, -200.0);
        assert!(!sim.settled(), "a drag keeps the layout warm");
        for _ in 0..20 {
            sim.step();
        }
        assert_eq!((sim.xs[1], sim.ys[1]), (500.0, -200.0));
        sim.release();
        assert_eq!(sim.alpha(), 1.0);
        assert_eq!(sim.settle(1000), SETTLE_STEPS);
    }

    #[test]
    fn links_to_missing_nodes_are_dropped_and_an_empty_graph_steps() {
        let mut sim = Sim::new(2, &[[0, 1], [1, 7]], &[], 240.0);
        sim.step();
        assert!(sim.xs.iter().all(|v| v.is_finite()));
        let mut empty = Sim::new(0, &[], &[], 240.0);
        assert_eq!(empty.settle(1000), SETTLE_STEPS);
        assert!(empty.is_empty());
    }
}
