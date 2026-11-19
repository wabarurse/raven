//! Golden tests: every expectation here was produced by the TypeScript originals
//! (`tui/golden/graph.ts` → `tui/golden/expected/graph.json`).

use serde_json::{Value, json};

use super::*;
use crate::assert_json;

fn golden() -> Value {
    serde_json::from_str(include_str!("../../../../../../tui/golden/expected/graph.json")).expect("golden parses")
}

fn list<'a>(golden: &'a Value, key: &str) -> &'a [Value] {
    golden[key].as_array().unwrap_or_else(|| panic!("{key} is a list"))
}

/// Numbers JSON cannot carry are written as strings in the cases.
fn num(value: &Value) -> f64 {
    match value {
        Value::String(text) => match text.as_str() {
            "NaN" => f64::NAN,
            "Infinity" => f64::INFINITY,
            "-Infinity" => f64::NEG_INFINITY,
            other => panic!("not a number: {other}"),
        },
        other => other.as_f64().unwrap_or_else(|| panic!("not a number: {other}")),
    }
}

/// Bit-for-bit, except that the sign of a zero is not something JSON keeps.
fn same(actual: f64, expected: f64) -> bool {
    actual == expected || actual.to_bits() == expected.to_bits()
}

fn symbol_json(symbol: NodeSymbol) -> Value {
    json!({ "color": symbol.color, "shape": symbol.shape.as_str() })
}

#[test]
fn symbols_match_the_typescript() {
    let golden = golden();
    let registry = golden["symbolTable"]["registry"].as_object().expect("registry");
    assert_eq!(registry.len(), NODE_SYMBOLS.len());
    for (kind, symbol) in NODE_SYMBOLS {
        assert_eq!(symbol_json(symbol), registry[kind], "{kind}");
    }
    assert_eq!(symbol_json(DEFAULT_SYMBOL), golden["symbolTable"]["fallback"]);
    let cases = list(&golden, "symbols");
    assert!(cases.len() >= 8);
    for case in cases {
        let kind = case["type"].as_str().expect("type");
        assert_eq!(symbol_json(symbol_for(kind)), case["symbol"], "{kind:?}");
    }
}

#[test]
fn degrees_match_the_typescript() {
    let golden = golden();
    let cases = list(&golden, "degree");
    assert!(cases.len() >= 4);
    for case in cases {
        let links: Vec<EntityLink> = serde_json::from_value(case["links"].clone()).expect("links");
        let degrees = entity_degrees(&links);
        assert_eq!(json!(degrees), case["degrees"]);
        for probe in case["probe"].as_array().expect("probe") {
            let (kind, id) = (probe["type"].as_str().unwrap(), probe["id"].as_str().unwrap());
            assert_eq!(json!(entity_key(kind, id)), probe["key"]);
            assert_eq!(json!(degree_for(&degrees, kind, id)), probe["degree"], "{kind}:{id}");
        }
        // `Array.prototype.sort` is stable, as `sort_by` is.
        let mut refs: Vec<EntityRef> = serde_json::from_value(case["sort"].clone()).expect("sort");
        refs.sort_by(|a, b| compare_by_degree(&degrees, a, b));
        let sorted: Vec<Value> = refs.iter().map(|r| json!({ "type": r.kind, "id": r.id })).collect();
        assert_eq!(json!(sorted), case["sorted"]);
    }
    let sizes = list(&golden, "fontSizes");
    assert!(sizes.len() >= 8);
    for case in sizes {
        let degree = num(&case["degree"]);
        assert!(same(graph_label_font_size(degree), num(&case["size"])), "font size for {degree}");
    }
}

fn cohesion_node(node: &Value) -> CohesionNode {
    CohesionNode {
        x: node["x"].as_f64(),
        y: node["y"].as_f64(),
        vx: node["vx"].as_f64(),
        vy: node["vy"].as_f64(),
    }
}

#[test]
fn cohesion_matches_the_typescript() {
    let golden = golden();
    assert!(same(COHESION_PER_REPEL, num(&golden["cohesionPerRepel"])));
    let strengths = list(&golden, "strength");
    assert!(strengths.len() >= 10);
    for case in strengths {
        let repel = num(&case["repel"]);
        assert!(same(cohesion_strength(repel), num(&case["strength"])), "strength for {repel}");
    }
    let forces = list(&golden, "force");
    assert!(forces.len() >= 9);
    for (at, case) in forces.iter().enumerate() {
        let (strength, alpha) = (num(&case["strength"]), num(&case["alpha"]));
        let mut nodes: Vec<CohesionNode> =
            case["nodes"].as_array().expect("nodes").iter().map(cohesion_node).collect();
        cohesion_force(strength, alpha, &mut nodes);
        for (node, expected) in nodes.iter().zip(case["result"].as_array().expect("result")) {
            assert_eq!(json!(node.vx), json!(expected["vx"].as_f64()), "force {at}: vx");
            assert_eq!(json!(node.vy), json!(expected["vy"].as_f64()), "force {at}: vy");
        }

        // The flat-array form the simulation uses agrees wherever every field is set.
        let placed: Vec<&CohesionNode> = nodes.iter().collect();
        if case["nodes"]
            .as_array()
            .unwrap()
            .iter()
            .all(|n| ["x", "y", "vx", "vy"].iter().all(|k| n[k].is_number()))
        {
            let before: Vec<CohesionNode> =
                case["nodes"].as_array().unwrap().iter().map(cohesion_node).collect();
            let xs: Vec<f32> = before.iter().map(|n| n.x.unwrap() as f32).collect();
            let ys: Vec<f32> = before.iter().map(|n| n.y.unwrap() as f32).collect();
            let mut vxs: Vec<f32> = before.iter().map(|n| n.vx.unwrap() as f32).collect();
            let mut vys: Vec<f32> = before.iter().map(|n| n.vy.unwrap() as f32).collect();
            apply_cohesion(strength as f32, alpha as f32, &xs, &ys, &mut vxs, &mut vys);
            for (i, node) in placed.iter().enumerate() {
                let close =
                    |flat: f32, exact: f64| (f64::from(flat) - exact).abs() <= 1e-4 * exact.abs().max(1.0);
                assert!(close(vxs[i], node.vx.unwrap()), "force {at}: flat vx {i}");
                assert!(close(vys[i], node.vy.unwrap()), "force {at}: flat vy {i}");
            }
        }
    }
}

/// The integration `tui/golden/graph.ts` runs: many-body repel, a link spring, the centering
/// translation and velocity decay over two unlinked 5-node chains — the same arithmetic in the
/// same order, so the positions agree to the last bit.
#[test]
fn a_settled_layout_matches_the_typescript() {
    const LINK_DISTANCE: f64 = 30.0;
    const CHAIN: usize = 5;
    let golden = golden();
    let cases = list(&golden, "settle");
    assert!(cases.len() >= 4);
    for case in cases {
        let repel = num(&case["repel"]);
        let cohesion = case["cohesion"].as_bool().expect("cohesion");
        let mut nodes = Vec::new();
        for chain in 0..2 {
            for i in 0..CHAIN {
                let i = i as f64;
                nodes.push(CohesionNode {
                    x: Some(if chain == 1 { 30.0 } else { -30.0 } + i * 4.0),
                    y: Some(i * 4.0 - 8.0),
                    vx: Some(0.0),
                    vy: Some(0.0),
                });
            }
        }
        let or_tiny = |value: f64| if value == 0.0 || value.is_nan() { 1e-6 } else { value };
        fn push(node: &mut CohesionNode, dx: f64, dy: f64) {
            node.vx = Some(node.vx.unwrap() + dx);
            node.vy = Some(node.vy.unwrap() + dy);
        }
        let mut alpha: f64 = 1.0;
        for _ in 0..400 {
            alpha -= alpha * 0.0228;
            for i in 0..nodes.len() {
                for j in i + 1..nodes.len() {
                    let dx = nodes[j].x.unwrap() - nodes[i].x.unwrap();
                    let dy = nodes[j].y.unwrap() - nodes[i].y.unwrap();
                    let w = (repel * alpha) / or_tiny(dx * dx + dy * dy);
                    push(&mut nodes[i], -(dx * w), -(dy * w));
                    push(&mut nodes[j], dx * w, dy * w);
                }
            }
            for chain in 0..2 {
                for i in 1..CHAIN {
                    let (a, b) = (chain * CHAIN + i - 1, chain * CHAIN + i);
                    let dx = nodes[b].x.unwrap() - nodes[a].x.unwrap();
                    let dy = nodes[b].y.unwrap() - nodes[a].y.unwrap();
                    let distance = or_tiny((dx * dx + dy * dy).sqrt());
                    let w = ((distance - LINK_DISTANCE) / distance) * alpha * 0.5;
                    push(&mut nodes[b], -(dx * w), -(dy * w));
                    push(&mut nodes[a], dx * w, dy * w);
                }
            }
            if cohesion {
                cohesion_force(cohesion_strength(repel), alpha, &mut nodes);
            }
            let count = nodes.len() as f64;
            let sx = nodes.iter().fold(0.0, |sum, node| sum + node.x.unwrap()) / count;
            let sy = nodes.iter().fold(0.0, |sum, node| sum + node.y.unwrap()) / count;
            for node in &mut nodes {
                let (vx, vy) = (node.vx.unwrap() * 0.6, node.vy.unwrap() * 0.6);
                node.vx = Some(vx);
                node.vy = Some(vy);
                // `node.x += node.vx - sx`: the right-hand side is evaluated first.
                node.x = Some(node.x.unwrap() + (vx - sx));
                node.y = Some(node.y.unwrap() + (vy - sy));
            }
        }
        let expected = case["nodes"].as_array().expect("nodes");
        assert_eq!(nodes.len(), expected.len());
        for (at, (node, expected)) in nodes.iter().zip(expected).enumerate() {
            for (name, value) in [("x", node.x), ("y", node.y), ("vx", node.vx), ("vy", node.vy)] {
                assert!(
                    same(value.unwrap(), num(&expected[name])),
                    "repel {repel} cohesion {cohesion}: node {at} {name} = {:?}, expected {}",
                    value.unwrap(),
                    expected[name]
                );
            }
        }
    }
}

#[test]
fn settings_and_views_match_the_typescript() {
    let golden = golden();
    assert_json!(serde_json::to_value(GraphSettings::default()).unwrap(), golden["defaults"], "defaults");
    let cases = list(&golden, "normalize");
    assert!(cases.len() >= 30);
    for case in cases {
        let result = serde_json::to_value(normalize_graph_settings(&case["value"])).unwrap();
        assert_json!(result, case["result"], "normalize {}", case["value"]);
    }
    let views = list(&golden, "views");
    assert!(views.len() >= 10);
    for case in views {
        let result = serde_json::to_value(parse_graph_views(case["raw"].as_str())).unwrap();
        assert_json!(result, case["result"], "views {}", case["raw"]);
    }
}

#[test]
fn built_graphs_match_the_typescript() {
    let golden = golden();
    let cases = list(&golden, "build");
    assert!(cases.len() >= 56);
    for case in cases {
        let name = case["name"].as_str().expect("name");
        let entities: Vec<GraphEntity> = serde_json::from_value(case["entities"].clone()).expect("entities");
        let relationships: Vec<EntityLink> =
            serde_json::from_value(case["relationships"].clone()).expect("relationships");
        let references: Vec<NoteGraphReference> =
            serde_json::from_value(case["references"].clone()).expect("references");
        let settings = normalize_graph_settings(&case["settings"]);
        assert_json!(
            serde_json::to_value(&settings).unwrap(),
            case["settings"],
            "{name}: settings survive the round trip"
        );

        let graph = build_graph(&entities, &relationships, &references, &settings);
        let nodes: Vec<Value> = graph
            .nodes
            .iter()
            .map(|n| {
                json!({ "id": n.id, "label": n.label, "type": n.kind, "val": n.val, "degree": n.degree,
                        "missing": n.missing, "tags": n.tags, "color": n.color })
            })
            .collect();
        let links: Vec<Value> = graph
            .links
            .iter()
            .map(|l| json!({ "source": l.source, "target": l.target, "directed": l.directed }))
            .collect();
        assert_eq!(json!(nodes), case["nodes"], "{name}: nodes");
        assert_eq!(json!(links), case["links"], "{name}: links");
    }
}
