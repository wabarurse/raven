//! What the graph flows ask the harness (phase 7): which nodes there are, where they were
//! drawn, which of them were named.

use crossterm::event::{KeyCode, MouseButton, MouseEventKind};
use raven_tui::graph::pane::Row;

use super::Harness;

impl Harness {
    /// The labels of the graph's nodes, in the model's order.
    pub fn graph_nodes(&self) -> Vec<String> {
        self.app.graph.model.graph.nodes.iter().map(|node| node.label.clone()).collect()
    }

    /// The position in the model of the node labelled `label`.
    pub fn graph_node(&self, label: &str) -> usize {
        let nodes = &self.app.graph.model.graph.nodes;
        nodes
            .iter()
            .position(|node| node.label == label)
            .unwrap_or_else(|| panic!("no node {label:?} in the graph: {:?}", self.graph_nodes()))
    }

    /// The names the last frame painted on the canvas — the desktop specs' `fillText` spy.
    pub fn graph_labels(&mut self) -> Vec<String> {
        self.draw();
        let graph = &self.app.graph;
        graph
            .canvas
            .labels
            .iter()
            .map(|label| graph.model.graph.nodes[label.node as usize].label.clone())
            .collect()
    }

    /// The screen cell the node labelled `label` was drawn in.
    pub fn graph_cell(&mut self, label: &str) -> (u16, u16) {
        self.draw();
        let node = self.graph_node(label);
        self.app
            .graph
            .canvas
            .cell_of_node(node)
            .unwrap_or_else(|| panic!("{label:?} is not on the canvas:\n{}", self.screen()))
    }

    /// Where the simulation has the node labelled `label`.
    pub fn graph_position(&self, label: &str) -> (f32, f32) {
        let node = self.graph_node(label);
        (self.app.graph.xs[node], self.app.graph.ys[node])
    }

    /// Where a node is on the canvas, in braille dots from its top-left corner.
    pub fn graph_dot(&mut self, label: &str) -> (f32, f32) {
        self.draw();
        let (x, y) = self.graph_position(label);
        let area = self.app.graph.canvas.area;
        self.app.graph.view.dot((area.width, area.height), x, y)
    }

    pub fn right_click(&mut self, column: u16, row: u16) {
        self.mouse(MouseEventKind::Down(MouseButton::Right), column, row);
        self.mouse(MouseEventKind::Up(MouseButton::Right), column, row);
    }

    /// The newest toast's text.
    pub fn last_toast(&self) -> Option<String> {
        self.app.shell.toasts.last().map(|toast| toast.text.clone())
    }

    /// Moves the keyboard to a row of the graph's settings pane, with the arrow keys.
    pub fn pane_go(&mut self, row: Row) {
        for key in [KeyCode::Up, KeyCode::Down] {
            for _ in 0..64 {
                if self.app.graph.pane.selected == row {
                    return;
                }
                self.key(key);
            }
        }
        panic!("the pane has no row {row:?}: it stopped on {:?}", self.app.graph.pane.selected);
    }
}
