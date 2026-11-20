//! Port of `shared/graph/src/cohesion.ts` (WAB-237): a weak gravity toward the origin that keeps
//! disconnected subgraphs near one another. d3-force's `center` only translates the layout;
//! nothing else acts between two components that share no link, so the repel pushes them apart
//! until alpha decays. The pull grows with a node's distance, so it barely moves neighbours
//! inside a cluster but keeps growing for anything drifting off.

/// Gravity per unit of repel strength. The repel is user-tunable (20…800) and the distance
/// between components is set by the ratio of the two forces, so gravity follows the repel.
pub const COHESION_PER_REPEL: f64 = 1.0 / 2400.0;

/// Gravity strength that balances a given many-body repel strength (magnitude).
pub fn cohesion_strength(repel: f64) -> f64 {
    if repel.is_finite() && repel > 0.0 { repel * COHESION_PER_REPEL } else { 0.0 }
}

/// The part of a simulation node this force reads and writes; a field is `None` until the
/// simulation has given it a value, as in d3.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct CohesionNode {
    pub x: Option<f64>,
    pub y: Option<f64>,
    pub vx: Option<f64>,
    pub vy: Option<f64>,
}

/// One tick of the force over d3-shaped nodes: `createCohesionForce(strength)` then `force(alpha)`.
pub fn cohesion_force(strength: f64, alpha: f64, nodes: &mut [CohesionNode]) {
    let k = strength * alpha;
    if !k.is_finite() || k == 0.0 {
        return;
    }
    // JavaScript's `if (x)`: zero and NaN leave the velocity alone.
    let pulls = |position: f64| position != 0.0 && !position.is_nan();
    for node in nodes {
        let (x, y) = (node.x.unwrap_or(0.0), node.y.unwrap_or(0.0));
        if pulls(x) {
            node.vx = Some(node.vx.unwrap_or(0.0) - x * k);
        }
        if pulls(y) {
            node.vy = Some(node.vy.unwrap_or(0.0) - y * k);
        }
    }
}

/// The same tick over the flat `f32` arrays the terminal app's simulation keeps (plan §2).
pub fn apply_cohesion(strength: f32, alpha: f32, xs: &[f32], ys: &[f32], vxs: &mut [f32], vys: &mut [f32]) {
    let k = strength * alpha;
    if !k.is_finite() || k == 0.0 {
        return;
    }
    for (velocity, position) in vxs.iter_mut().zip(xs).chain(vys.iter_mut().zip(ys)) {
        if *position != 0.0 && !position.is_nan() {
            *velocity -= position * k;
        }
    }
}
