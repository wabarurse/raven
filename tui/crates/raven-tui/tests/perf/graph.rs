//! Phase 7's budgets (plan §2): a simulation step at 5 000 nodes, settling 1 000 nodes, a graph
//! frame at 200×60, and no work once the layout has settled.
//!
//! The graphs are shaped like the spike's (appendix A.2): about 1.37 links per node, a few
//! hubs, most notes with one or two links.

use std::time::Instant;

use raven_tui::graph::sim::{SETTLE_STEPS, Sim};

use crate::{HEADROOM, Timings, ms, release_only};

/// A fixed-seed graph of `nodes` nodes and about 1.37 links per node.
pub fn links(nodes: usize) -> Vec<[u32; 2]> {
    let mut state = 0x2545_f491u32;
    let mut next = move |below: usize| {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        (state as usize) % below.max(1)
    };
    let mut links = Vec::new();
    for node in 1..nodes {
        // Half the notes link to a hub among the first tenth, the rest to any earlier note.
        let target = if next(2) == 0 { next((node / 10).max(1)) } else { next(node) };
        links.push([node as u32, target as u32]);
    }
    for _ in 0..nodes * 37 / 100 {
        let (a, b) = (next(nodes), next(nodes));
        if a != b {
            links.push([a as u32, b as u32]);
        }
    }
    links
}

fn step_times(nodes: usize) -> (Timings, usize) {
    let links = links(nodes);
    let mut sim = Sim::new(nodes, &links, &[], 240.0);
    // The budget is one thread's; more than 5 000 nodes use several.
    sim.set_threads(1);
    let samples = (0..SETTLE_STEPS)
        .map(|_| {
            let began = Instant::now();
            sim.step();
            ms(began.elapsed())
        })
        .collect();
    assert!(sim.settled());
    assert!(sim.xs.iter().chain(&sim.ys).all(|v| v.is_finite()), "every position is finite");
    (Timings::of(samples), links.len())
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn graph_step_at_5000_nodes() {
    release_only();
    let (times, links) = step_times(5000);
    println!(
        "graph step, 5 000 nodes / {links} links: average {:.3} ms, median {:.3} ms, worst {:.3} ms (budget 2 ms)",
        times.average(),
        times.median(),
        times.worst()
    );
    assert!(times.average() <= 2.0 * HEADROOM, "a step averaged {:.3} ms", times.average());
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn graph_settle_at_1000_nodes() {
    release_only();
    let links = links(1000);
    let samples: Vec<f64> = (0..5)
        .map(|_| {
            let mut sim = Sim::new(1000, &links, &[], 240.0);
            let began = Instant::now();
            assert_eq!(sim.settle(usize::MAX), SETTLE_STEPS);
            ms(began.elapsed())
        })
        .collect();
    let times = Timings::of(samples);
    println!(
        "graph settle ({SETTLE_STEPS} steps), 1 000 nodes / {} links: median {:.1} ms, worst {:.1} ms, {:.3} ms a step (budget 100 ms)",
        links.len(),
        times.median(),
        times.worst(),
        times.median() / SETTLE_STEPS as f64
    );
    assert!(times.median() <= 100.0 * HEADROOM, "settling took {:.1} ms", times.median());
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn graph_settle_at_5000_and_20000_nodes() {
    release_only();
    for nodes in [5000usize, 20_000] {
        let links = links(nodes);
        let mut sim = Sim::new(nodes, &links, &[], 240.0);
        let began = Instant::now();
        assert_eq!(sim.settle(usize::MAX), SETTLE_STEPS);
        let took = ms(began.elapsed());
        println!(
            "graph settle ({SETTLE_STEPS} steps), {nodes} nodes / {} links: {took:.0} ms, {:.3} ms a step",
            links.len(),
            took / SETTLE_STEPS as f64
        );
        assert!(sim.xs.iter().chain(&sim.ys).all(|v| v.is_finite()));
    }
}
