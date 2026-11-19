//! Port of `shared/graph/src/core/symbols.ts`: the registry mapping a node type to its colour
//! and shape. `drawSymbol` paints a canvas and is not ported; the terminal graph draws its own
//! glyph per `NodeShape` (plan §6 P7).

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NodeShape {
    Circle,
    Square,
    Diamond,
    Triangle,
}

impl NodeShape {
    pub fn as_str(self) -> &'static str {
        match self {
            NodeShape::Circle => "circle",
            NodeShape::Square => "square",
            NodeShape::Diamond => "diamond",
            NodeShape::Triangle => "triangle",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct NodeSymbol {
    pub color: &'static str,
    pub shape: NodeShape,
}

/// Adding an entity type is one entry here, no change to the renderer.
pub const NODE_SYMBOLS: [(&str, NodeSymbol); 2] = [
    ("note", NodeSymbol { color: "#6ea8fe", shape: NodeShape::Circle }),
    ("hnote", NodeSymbol { color: "#f7a072", shape: NodeShape::Diamond }),
];

/// Fallback for unknown and future types, so the graph never fails to draw a node.
pub const DEFAULT_SYMBOL: NodeSymbol = NodeSymbol { color: "#9aa0a6", shape: NodeShape::Circle };

pub fn symbol_for(kind: &str) -> NodeSymbol {
    NODE_SYMBOLS.iter().find(|(name, _)| *name == kind).map_or(DEFAULT_SYMBOL, |(_, symbol)| *symbol)
}
