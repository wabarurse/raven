//! `desktop/e2e/graph-disconnected-groups.spec.ts` (WAB-237): unlinked subgraphs settle beside
//! the rest of the graph instead of being repelled out of view — a hub cluster plus six
//! unlinked pairs, every edge a two-way reference, notes-only scope.

use serde_json::json;

use crate::support::Harness;

const PAIRS: usize = 6;
const SPOKES: usize = 18;

fn notes() -> Vec<(String, String)> {
    let hub: Vec<String> = (0..SPOKES).map(|i| format!("[[Hub {i}]]")).collect();
    let mut notes = vec![("Hub".to_owned(), hub.join(" "))];
    notes.extend((0..SPOKES).map(|i| (format!("Hub {i}"), "[[Hub]]".to_owned())));
    for p in 0..PAIRS {
        notes.push((format!("Pair {p} A"), format!("[[Pair {p} B]]")));
        notes.push((format!("Pair {p} B"), format!("[[Pair {p} A]]")));
    }
    notes
}

#[test]
fn unlinked_groups_settle_beside_the_rest_of_the_graph_instead_of_off_canvas() {
    let notes = notes();
    let notes: Vec<(&str, &str)> =
        notes.iter().map(|(title, text)| (title.as_str(), text.as_str())).collect();
    let harness = Harness::with_notes(120, 40, &notes);
    // `localStorage.setItem('twozero.graph.settings', { scope: 'notes', orphans: false })`
    let mut saved = harness.saved_settings();
    saved.set("twozero.graph.settings", json!({ "scope": "notes", "orphans": false }));
    saved.save().expect("settings.json is written");
    let mut harness = harness.relaunch();

    harness.show_graph();
    // The settings pane starts closed, so the whole canvas is visible.
    assert!(!harness.app.graph.pane.open);
    assert!(!harness.app.graph.settling, "the layout has settled");
    assert_eq!(harness.graph_nodes().len(), SPOKES + 1 + PAIRS * 2);
    let screen = harness.screen();
    assert!(screen.contains("31 items · 48 links"), "{screen}");

    // Every node is inside the canvas.
    let canvas = harness.app.graph.canvas.area;
    let (width, height) = (f32::from(canvas.width) * 2.0, f32::from(canvas.height) * 4.0);
    assert_eq!(harness.app.graph.canvas.visible, SPOKES + 1 + PAIRS * 2);
    for label in harness.graph_nodes() {
        let (x, y) = harness.graph_dot(&label);
        assert!(
            (0.0..width).contains(&x) && (0.0..height).contains(&y),
            "{label} is off the canvas at ({x}, {y})"
        );
    }
    // Every edge is two-way, so every node has two links and a name; the hub's is painted,
    // and so is at least one end of every pair (a name is skipped only where it would cover another).
    let labels = harness.graph_labels();
    assert!(labels.contains(&"Hub".to_owned()));
    for p in 0..PAIRS {
        let named = [format!("Pair {p} A"), format!("Pair {p} B")].iter().any(|label| labels.contains(label));
        assert!(named, "pair {p} has a name on the canvas: {labels:?}\n{screen}");
    }

    // The pairs did not collapse into specks: the view did not have to zoom out to cover
    // groups flung far away. The two ends of a pair are columns apart.
    let gaps: Vec<f32> = (0..PAIRS)
        .map(|p| {
            let (a, b) =
                (harness.graph_dot(&format!("Pair {p} A")), harness.graph_dot(&format!("Pair {p} B")));
            (a.0 - b.0).hypot(a.1 - b.1)
        })
        .collect();
    let least = gaps.iter().copied().fold(f32::INFINITY, f32::min);
    assert!(least > 6.0, "the closest pair is {least} dots apart: {gaps:?}");

    // And in the simulation's own units the groups sit just outside the hub cluster — d3 with
    // the cohesion force puts the farthest node 249 units out for this graph (the golden case
    // "a hub and six unlinked pairs"); without the force the pairs drift past a thousand.
    let farthest = harness
        .graph_nodes()
        .iter()
        .map(|label| {
            let (x, y) = harness.graph_position(label);
            x.hypot(y)
        })
        .fold(0f32, f32::max);
    assert!((150.0..330.0).contains(&farthest), "the farthest node is {farthest} units from the middle");
}
