//! The graph thread: the only place the graph is built or laid out.
//!
//! The UI thread sends the knowledge index and the graph settings when either changes
//! ([`GraphRequest::Load`]) and carries on. This thread builds the model with
//! [`raven_core::graph::build_graph`], steps the simulation and publishes positions: a
//! [`GraphEvent::Built`] when there is a new model, then a [`GraphEvent::Frame`] about thirty
//! times a second while the layout is still moving. Once it has settled the thread blocks on
//! its channel — an idle graph costs nothing — until the next request.
//!
//! [`Worker`] is the thread's state and does no waiting, so the tests and the scripted harness
//! drive it directly: `handle` a request, then `settle`.

use std::sync::Arc;
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, RecvTimeoutError, Sender};
use raven_core::graph::{EntityLink, Graph, GraphEntity, GraphSettings, build_graph};
use raven_core::knowledge::{NoteFile, NoteIndex, note_attachment_references};

use super::sim::Sim;
use crate::event::Event;

/// The thread's name; the panic hook leaves a panic on it to [`answer`].
pub const THREAD: &str = "graph";
/// What the status bar says when the graph could not be made.
pub const FAILED: &str = "the graph could not be drawn: its layout failed";
/// A frame of positions goes out this often while the layout moves.
pub const FRAME: Duration = Duration::from_millis(33);
/// Steps between two frames: 300 steps settle in about 1.3 seconds.
pub const STEPS_PER_FRAME: usize = 8;
/// A frame's steps stop early after this long, so a huge graph still shows about 30 frames a second.
const SLICE: Duration = Duration::from_millis(16);

#[derive(Clone, Debug)]
pub enum GraphRequest {
    /// Build the graph of this index under these settings and lay it out. Nodes that were
    /// there before keep their place. `reset` reheats a layout that did not change (recentre).
    Load {
        generation: u64,
        index: Arc<NoteIndex>,
        settings: Box<GraphSettings>,
        reset: bool,
        /// What the server and the file rows add (phase 9): handwritten notes, stored files and
        /// authored links.
        extra: Arc<Extra>,
    },
    /// A node follows the pointer.
    Drag { node: u32, x: f32, y: f32 },
    /// The pointer let the node go.
    Release,
    /// The graph left the screen: stop stepping until the next [`GraphRequest::Load`].
    Pause,
}

/// A load is told apart by its generation; the app never sends two with one.
impl PartialEq for GraphRequest {
    fn eq(&self, other: &Self) -> bool {
        match (self, other) {
            (Self::Load { generation: a, .. }, Self::Load { generation: b, .. }) => a == b,
            (Self::Drag { node: a, x: ax, y: ay }, Self::Drag { node: b, x: bx, y: by }) => {
                a == b && ax.to_bits() == bx.to_bits() && ay.to_bits() == by.to_bits()
            }
            (Self::Release, Self::Release) | (Self::Pause, Self::Pause) => true,
            _ => false,
        }
    }
}

impl Eq for GraphRequest {}

/// The graph as the canvas needs it: the model, and its links and neighbours by node position.
#[derive(Clone, Debug, Default)]
pub struct Model {
    pub graph: Graph,
    /// Each link's `[source, target]` as positions in `graph.nodes`.
    pub ends: Vec<[u32; 2]>,
    /// Each node's neighbours, either direction.
    pub neighbors: Vec<Vec<u32>>,
    /// The order Tab walks the nodes in: most links first, then by name.
    pub order: Vec<u32>,
}

impl Model {
    pub fn new(graph: Graph) -> Self {
        let at: std::collections::HashMap<&str, u32> =
            graph.nodes.iter().enumerate().map(|(index, node)| (node.id.as_str(), index as u32)).collect();
        let ends: Vec<[u32; 2]> = graph
            .links
            .iter()
            .filter_map(|link| Some([*at.get(link.source.as_str())?, *at.get(link.target.as_str())?]))
            .collect();
        let mut neighbors = vec![Vec::new(); graph.nodes.len()];
        for [source, target] in &ends {
            if !neighbors[*source as usize].contains(target) {
                neighbors[*source as usize].push(*target);
            }
            if !neighbors[*target as usize].contains(source) {
                neighbors[*target as usize].push(*source);
            }
        }
        let mut order: Vec<u32> = (0..graph.nodes.len() as u32).collect();
        order.sort_by(|a, b| {
            let (a, b) = (&graph.nodes[*a as usize], &graph.nodes[*b as usize]);
            b.degree.cmp(&a.degree).then_with(|| a.label.to_lowercase().cmp(&b.label.to_lowercase()))
        });
        drop(at);
        Self { graph, ends, neighbors, order }
    }

    pub fn position(&self, id: &str) -> Option<usize> {
        self.graph.nodes.iter().position(|node| node.id == id)
    }
}

#[derive(Clone, Debug)]
pub enum GraphEvent {
    /// The model of the load with this generation, and where its nodes are now. `changed` says
    /// the nodes or links differ from the model before (the view fits again).
    Built { generation: u64, model: Arc<Model>, xs: Arc<[f32]>, ys: Arc<[f32]>, changed: bool, settled: bool },
    /// Where the nodes have moved to. `settled`: this is the last frame until something changes.
    Frame { generation: u64, xs: Arc<[f32]>, ys: Arc<[f32]>, settled: bool },
}

/// The thread's state.
#[derive(Default)]
pub struct Worker {
    generation: u64,
    model: Option<Arc<Model>>,
    sim: Option<Sim>,
    repel: f64,
    paused: bool,
    /// The positions were published since the simulation last moved.
    published: bool,
}

/// What the graph gets besides the notes (phase 9): the stored files (id, name, the stable
/// address a note embeds them by), the handwritten notes (id, label) and the authored links
/// of `/api/links`. The desktop asks for the last two only in the "everything" scope.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Extra {
    pub files: Vec<(String, String, String)>,
    pub hnotes: Vec<(String, String)>,
    pub links: Vec<EntityLink>,
}

/// The graph's inputs, as `GraphPane.svelte` gathers them: the stored files, every note with
/// its tags, the handwritten notes; the authored links; the references the index found and the
/// notes' attachment references (`noteAttachmentReferences`).
fn build(index: &NoteIndex, settings: &GraphSettings, extra: &Extra) -> Graph {
    let files = extra.files.iter().map(|(id, name, _)| GraphEntity {
        kind: "file".to_owned(),
        id: id.clone(),
        label: name.clone(),
        tags: None,
    });
    let notes = index.notes().enumerate().map(|(position, note)| GraphEntity {
        kind: "note".to_owned(),
        id: note.id.clone(),
        label: note.title.clone(),
        tags: Some(index.metadata_at(position).tags.clone()),
    });
    let hnotes = extra.hnotes.iter().map(|(id, label)| GraphEntity {
        kind: "hnote".to_owned(),
        id: id.clone(),
        label: label.clone(),
        tags: None,
    });
    let entities: Vec<GraphEntity> = files.chain(notes).chain(hnotes).collect();
    let mut references = index.graph_references();
    if !extra.files.is_empty() {
        let files: Vec<NoteFile<'_>> =
            extra.files.iter().map(|(id, _, url)| NoteFile { id: id.as_str(), url: url.as_str() }).collect();
        references.extend(note_attachment_references(index.notes(), &files));
    }
    build_graph(&entities, &extra.links, &references, settings)
}

impl Worker {
    pub fn new() -> Self {
        Self::default()
    }

    /// The layout is still moving and the graph is on screen.
    pub fn running(&self) -> bool {
        !self.paused && self.sim.as_ref().is_some_and(|sim| !sim.settled())
    }

    fn positions(&self) -> (Arc<[f32]>, Arc<[f32]>) {
        match &self.sim {
            Some(sim) => (sim.xs.as_slice().into(), sim.ys.as_slice().into()),
            None => (Arc::from([]), Arc::from([])),
        }
    }

    fn frame(&mut self) -> GraphEvent {
        let (xs, ys) = self.positions();
        self.published = true;
        let settled = self.sim.as_ref().is_none_or(Sim::settled);
        GraphEvent::Frame { generation: self.generation, xs, ys, settled }
    }

    /// Carries out one request.
    pub fn handle(&mut self, request: GraphRequest) -> Vec<GraphEvent> {
        match request {
            GraphRequest::Load { generation, index, settings, reset, extra } => {
                self.generation = generation;
                self.paused = false;
                let model = Model::new(build(&index, &settings, &extra));
                let same = self.model.as_ref().is_some_and(|old| {
                    old.ends == model.ends
                        && old.graph.nodes.len() == model.graph.nodes.len()
                        && old.graph.nodes.iter().zip(&model.graph.nodes).all(|(a, b)| a.id == b.id)
                });
                let repel = settings.repel;
                match (&mut self.sim, same) {
                    (Some(sim), true) => {
                        // The same nodes and links: the layout stands, unless the forces
                        // changed or it was asked to move again.
                        if repel != self.repel {
                            sim.set_repel(repel as f32);
                            sim.reheat();
                        } else if reset {
                            sim.reheat();
                        }
                    }
                    _ => {
                        // Nodes that were there keep their place (`previous` in ForceGraph.svelte).
                        let before: std::collections::HashMap<&str, (f32, f32)> =
                            match (&self.model, &self.sim) {
                                (Some(old), Some(sim)) => old
                                    .graph
                                    .nodes
                                    .iter()
                                    .enumerate()
                                    .map(|(at, node)| (node.id.as_str(), (sim.xs[at], sim.ys[at])))
                                    .collect(),
                                _ => Default::default(),
                            };
                        let placed: Vec<Option<(f32, f32)>> = model
                            .graph
                            .nodes
                            .iter()
                            .map(|node| before.get(node.id.as_str()).copied())
                            .collect();
                        let sim = Sim::new(model.graph.nodes.len(), &model.ends, &placed, repel as f32);
                        drop(before);
                        self.sim = Some(sim);
                    }
                }
                self.repel = repel;
                let model = Arc::new(model);
                self.model = Some(model.clone());
                let (xs, ys) = self.positions();
                self.published = true;
                let settled = self.sim.as_ref().is_none_or(Sim::settled);
                vec![GraphEvent::Built { generation, model, xs, ys, changed: !same, settled }]
            }
            GraphRequest::Drag { node, x, y } => {
                if let Some(sim) = &mut self.sim {
                    sim.pin(node as usize, x, y);
                    self.published = false;
                }
                Vec::new()
            }
            GraphRequest::Release => {
                if let Some(sim) = &mut self.sim {
                    sim.release();
                }
                Vec::new()
            }
            GraphRequest::Pause => {
                self.paused = true;
                Vec::new()
            }
        }
    }

    /// One frame's worth of steps, and the positions after them. `None` when nothing moves.
    pub fn advance(&mut self, slice: Option<Duration>) -> Option<GraphEvent> {
        if !self.running() {
            return None;
        }
        let sim = self.sim.as_mut()?;
        let began = Instant::now();
        for step in 0..STEPS_PER_FRAME {
            if sim.settled() || step > 0 && slice.is_some_and(|slice| began.elapsed() >= slice) {
                break;
            }
            sim.step();
        }
        Some(self.frame())
    }

    /// Steps until nothing moves, without waiting between frames: what the thread does over a
    /// second or so, at once. Returns the last frame, if anything moved. A drag in progress
    /// never settles; it gets one frame's steps.
    pub fn settle(&mut self) -> Option<GraphEvent> {
        if !self.running() {
            return None;
        }
        let sim = self.sim.as_mut()?;
        sim.settle(if sim.held() { STEPS_PER_FRAME } else { 2 * super::sim::SETTLE_STEPS });
        Some(self.frame())
    }
}

/// Of a batch of waiting requests, the ones still worth carrying out: only the newest load
/// (and the newest place of a dragged node), in the order they came.
pub fn newest(batch: Vec<GraphRequest>) -> Vec<GraphRequest> {
    let last_load = batch.iter().rposition(|request| matches!(request, GraphRequest::Load { .. }));
    let last_drag = batch.iter().rposition(|request| matches!(request, GraphRequest::Drag { .. }));
    batch
        .into_iter()
        .enumerate()
        .filter(|(at, request)| match request {
            GraphRequest::Load { .. } => Some(*at) == last_load,
            GraphRequest::Drag { .. } => Some(*at) == last_drag,
            GraphRequest::Release | GraphRequest::Pause => true,
        })
        .map(|(_, request)| request)
        .collect()
}

/// Carries out one request; a panic in it becomes a notice and a fresh worker — the graph is
/// derived data, and losing it must not end the app.
pub fn answer(worker: &mut Worker, request: GraphRequest) -> Vec<Event> {
    guarded(worker, |worker| worker.handle(request))
}

fn guarded(worker: &mut Worker, work: impl FnOnce(&mut Worker) -> Vec<GraphEvent>) -> Vec<Event> {
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| work(worker))) {
        Ok(events) => events.into_iter().map(Event::Graph).collect(),
        Err(_) => {
            *worker = Worker::new();
            vec![Event::Notice(FAILED.to_owned())]
        }
    }
}

/// Starts the thread. It sleeps until a request arrives, steps while the layout moves — a
/// frame's worth, then a wait for the rest of the frame or the next request — and ends when the
/// request sender is dropped.
pub fn spawn(requests: Receiver<GraphRequest>, events: Sender<Event>) -> JoinHandle<()> {
    std::thread::Builder::new()
        .name(THREAD.to_owned())
        .spawn(move || {
            let mut worker = Worker::new();
            let mut first: Option<GraphRequest> = None;
            loop {
                // Idle: nothing to step, so nothing wakes this thread but a request.
                let request = match first.take() {
                    Some(request) => Some(request),
                    None if worker.running() => None,
                    None => match requests.recv() {
                        Ok(request) => Some(request),
                        Err(_) => return,
                    },
                };
                if let Some(request) = request {
                    let waiting: Vec<GraphRequest> =
                        std::iter::once(request).chain(requests.try_iter()).collect();
                    for request in newest(waiting) {
                        for event in answer(&mut worker, request) {
                            if events.send(event).is_err() {
                                return;
                            }
                        }
                    }
                    continue;
                }
                let began = Instant::now();
                for event in guarded(&mut worker, |worker| worker.advance(Some(SLICE)).into_iter().collect())
                {
                    if events.send(event).is_err() {
                        return;
                    }
                }
                // The rest of the frame, unless a request comes first.
                match requests.recv_timeout(FRAME.saturating_sub(began.elapsed())) {
                    Ok(request) => first = Some(request),
                    Err(RecvTimeoutError::Timeout) => {}
                    Err(RecvTimeoutError::Disconnected) => return,
                }
            }
        })
        .expect("the graph thread starts")
}

#[cfg(test)]
mod tests {
    use crossbeam_channel::unbounded;
    use raven_core::Note;

    use super::*;

    fn note(id: &str, title: &str, content: &str) -> Note {
        Note {
            id: id.to_owned(),
            title: title.to_owned(),
            content: content.to_owned(),
            is_bookmarked: false,
            is_public: false,
            created_at: "2026-11-13T00:00:00.000Z".to_owned(),
            updated_at: "2026-11-13T00:00:00.000Z".to_owned(),
        }
    }

    fn index(notes: Vec<Note>) -> Arc<NoteIndex> {
        Arc::new(NoteIndex::build(Arc::new(notes)))
    }

    fn triangle() -> Arc<NoteIndex> {
        index(vec![
            note("a", "Alpha", "[[Beta]] [[Gamma]] #topic"),
            note("b", "Beta", "[[Gamma]]"),
            note("c", "Gamma", ""),
            note("d", "Alone", ""),
        ])
    }

    fn load(generation: u64, index: &Arc<NoteIndex>, settings: GraphSettings) -> GraphRequest {
        GraphRequest::Load {
            generation,
            index: index.clone(),
            settings: Box::new(settings),
            reset: false,
            extra: Arc::default(),
        }
    }

    #[test]
    fn a_load_builds_the_model_and_settles() {
        let mut worker = Worker::new();
        let events = worker.handle(load(1, &triangle(), GraphSettings::default()));
        let [GraphEvent::Built { generation: 1, model, xs, changed: true, settled: false, .. }] = &events[..]
        else {
            panic!("one built model: {events:?}");
        };
        // Orphans are off by default: the unlinked note is not in the graph.
        let labels: Vec<&str> = model.graph.nodes.iter().map(|node| node.label.as_str()).collect();
        assert_eq!(labels, ["Alpha", "Beta", "Gamma"]);
        assert_eq!(model.ends, [[0, 1], [0, 2], [1, 2]]);
        assert_eq!(model.neighbors[2], [0, 1]);
        assert_eq!(xs.len(), 3);
        assert!(worker.running());
        let Some(GraphEvent::Frame { settled: true, xs, ys, .. }) = worker.settle() else {
            panic!("a last frame")
        };
        assert!(xs.iter().chain(ys.iter()).all(|v| v.is_finite()));
        assert!(!worker.running());
        assert!(worker.settle().is_none(), "a settled graph has nothing to do");
        assert!(worker.advance(None).is_none());
    }

    #[test]
    fn the_same_graph_keeps_its_layout_and_a_new_node_keeps_the_old_places() {
        let mut worker = Worker::new();
        let index = triangle();
        worker.handle(load(1, &index, GraphSettings::default()));
        let Some(GraphEvent::Frame { xs: settled_xs, .. }) = worker.settle() else { panic!() };

        // A display setting: the same nodes and links, nothing moves.
        let events =
            worker.handle(load(2, &index, GraphSettings { arrows: true, ..GraphSettings::default() }));
        let [GraphEvent::Built { changed: false, settled: true, xs, .. }] = &events[..] else {
            panic!("{events:?}")
        };
        assert_eq!(xs, &settled_xs);
        assert!(!worker.running());

        // The repulsion slider: the same graph, moving again.
        let events =
            worker.handle(load(3, &index, GraphSettings { repel: 800.0, ..GraphSettings::default() }));
        assert!(matches!(&events[..], [GraphEvent::Built { changed: false, settled: false, .. }]));
        worker.settle();

        // Recentre reheats what did not change.
        let reset = GraphRequest::Load {
            generation: 4,
            index: index.clone(),
            settings: Box::new(GraphSettings { repel: 800.0, ..GraphSettings::default() }),
            reset: true,
            extra: Arc::default(),
        };
        assert!(matches!(
            &worker.handle(reset)[..],
            [GraphEvent::Built { changed: false, settled: false, .. }]
        ));
        let Some(GraphEvent::Frame { xs: before, ys: before_ys, .. }) = worker.settle() else { panic!() };

        // Orphans on: a fourth node, and the three that were there start where they were.
        let events = worker.handle(load(
            5,
            &index,
            GraphSettings { orphans: true, repel: 800.0, ..GraphSettings::default() },
        ));
        let [GraphEvent::Built { changed: true, model, xs, ys, .. }] = &events[..] else {
            panic!("{events:?}")
        };
        assert_eq!(model.graph.nodes.len(), 4);
        for (at, node) in model.graph.nodes.iter().enumerate().filter(|(_, node)| node.label != "Alone") {
            let was = ["Alpha", "Beta", "Gamma"]
                .iter()
                .position(|label| *label == node.label)
                .expect("an old node");
            assert_eq!((xs[at], ys[at]), (before[was], before_ys[was]), "{} kept its place", node.label);
        }
    }

    #[test]
    fn tab_order_is_most_links_first_then_by_name() {
        let mut worker = Worker::new();
        let events =
            worker.handle(load(1, &triangle(), GraphSettings { tags: true, ..GraphSettings::default() }));
        let [GraphEvent::Built { model, .. }] = &events[..] else { panic!() };
        let order: Vec<&str> =
            model.order.iter().map(|at| model.graph.nodes[*at as usize].label.as_str()).collect();
        assert_eq!(order, ["Alpha", "Beta", "Gamma", "#topic"]);
    }

    #[test]
    fn a_drag_holds_the_node_and_keeps_the_layout_moving_until_release() {
        let mut worker = Worker::new();
        worker.handle(load(1, &triangle(), GraphSettings::default()));
        worker.settle();
        assert!(worker.handle(GraphRequest::Drag { node: 1, x: 300.0, y: 40.0 }).is_empty());
        assert!(worker.running());
        let Some(GraphEvent::Frame { xs, ys, settled: false, .. }) = worker.advance(None) else { panic!() };
        assert_eq!((xs[1], ys[1]), (300.0, 40.0));
        worker.handle(GraphRequest::Release);
        let Some(GraphEvent::Frame { settled: true, xs, .. }) = worker.settle() else { panic!() };
        assert!(xs[1] != 300.0, "the node went back to the simulation");
    }

    #[test]
    fn only_the_newest_load_and_drag_of_a_batch_are_carried_out() {
        let index = triangle();
        let batch = vec![
            load(1, &index, GraphSettings::default()),
            GraphRequest::Drag { node: 0, x: 1.0, y: 1.0 },
            load(2, &index, GraphSettings::default()),
            GraphRequest::Drag { node: 0, x: 2.0, y: 2.0 },
            GraphRequest::Release,
        ];
        let kept = newest(batch);
        assert_eq!(
            kept,
            [
                load(2, &index, GraphSettings::default()),
                GraphRequest::Drag { node: 0, x: 2.0, y: 2.0 },
                GraphRequest::Release
            ]
        );
    }

    /// The thread itself: frames while the layout moves, then silence — it blocks on its
    /// channel and nothing wakes it.
    #[test]
    fn the_thread_publishes_frames_until_settled_and_then_sleeps() {
        let (requests, request_rx) = unbounded();
        let (event_tx, events) = unbounded();
        let thread = spawn(request_rx, event_tx);
        requests.send(load(1, &triangle(), GraphSettings::default())).expect("the thread listens");
        let mut frames = 0;
        let mut built = false;
        loop {
            match events.recv_timeout(Duration::from_secs(10)).expect("the layout settles") {
                Event::Graph(GraphEvent::Built { .. }) => built = true,
                Event::Graph(GraphEvent::Frame { settled, .. }) => {
                    frames += 1;
                    if settled {
                        break;
                    }
                }
                other => panic!("unexpected {other:?}"),
            }
        }
        assert!(built);
        // 300 steps, 8 a frame.
        assert_eq!(frames, super::super::sim::SETTLE_STEPS.div_ceil(STEPS_PER_FRAME));
        // Settled: no frame, no wake-up, until something is asked.
        assert!(events.recv_timeout(Duration::from_millis(250)).is_err(), "an idle graph sends nothing");
        // Paused mid-layout: silence too.
        requests
            .send(load(2, &triangle(), GraphSettings { orphans: true, ..GraphSettings::default() }))
            .unwrap();
        requests.send(GraphRequest::Pause).unwrap();
        while events.recv_timeout(Duration::from_millis(250)).is_ok() {}
        assert!(events.recv_timeout(Duration::from_millis(250)).is_err(), "a hidden graph sends nothing");
        drop(requests);
        thread.join().expect("the thread ends with its sender");
    }
}
