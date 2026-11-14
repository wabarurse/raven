//! The gallery's sample data: markdown notes for the store, and handwritten pages drawn here
//! with a small stroke font — thin dark ink on light ruled paper, at the size an iPad preview
//! has (a page 1224 × 1584 px, letters 20 px high), so legibility is judged honestly.

use image::{ImageBuffer, Rgb, RgbImage};

/// The markdown notes, in the order they are created (the first is opened at launch).
pub const NOTES: &[(&str, &str)] = &[
    (
        "welcome to the mockups",
        "# welcome to the mockups\n\nthis is **sample data** in a throwaway data dir: nothing here is synced or kept.\n\n\
         ## how to drive it\n\n- `ctrl-g` opens the gallery bar: `1` `2` `3` pick a section, `A`…`H` a variant, `enter` goes back in\n\
         - every variant is live: the keys on the third header row work on these notes\n\
         - `ctrl-q` (or `q` in the gallery bar) quits\n\n\
         ## the notes\n\n- [[vim cheat sheet]] has lines to move around in\n- [[project raven]] has tasks, a table and code\n\
         - [[graph layouts]] links to [[meeting notes 14 nov]] and [[reading list]]\n\n\
         > pick a letter per section and tell the orchestrator, e.g. \"vim C, full screen B, hnote B\".\n",
    ),
    (
        "vim cheat sheet",
        "# vim cheat sheet\n\n## moving\n\nh j k l move by one. w and b jump a word, 0 and $ go to the ends of a line, gg and G to the ends of the note.\n\n\
         ## changing\n\nx deletes a character, dd a line, yy copies one and p puts it back. u undoes, ctrl-r redoes.\n\n\
         ## modes\n\n- normal: keys are commands\n- insert: keys are text (i, a, o to enter, esc to leave)\n- visual: v or V, then move to select, y d c to act\n\n\
         ## a long paragraph to practise on\n\nThe quick brown fox jumps over the lazy dog while the graph settles into a quiet shape. Every note that links to another pulls it a little closer, and every pair of notes pushes the other away, so the picture that remains is the one where the pulls and the pushes balance. Move through this paragraph with w and b, or select a sentence with v and a few w presses.\n\n\
         1. first numbered line\n2. second numbered line\n3. third numbered line\n",
    ),
    (
        "project raven",
        "# project raven\n\n## tasks\n\n- [x] terminal app phases 1-11\n- [ ] undo and redo in the terminal\n- [ ] vim navigation\n- [ ] handwritten preview that can be read\n- [ ] full screen\n\n\
         ## budgets\n\n| what | budget | now |\n| --- | --- | --- |\n| launch | 120 ms | 41 ms |\n| keystroke | 8 ms | 1.2 ms |\n| frame | 16 ms | 3 ms |\n\n\
         ## code\n\n```rust\nfn main() {\n    println!(\"raven\");\n}\n```\n\nsee [[graph layouts]] and [[ideas]].\n",
    ),
    (
        "graph layouts",
        "# graph layouts\n\nsprings pull linked notes together and charges push every pair apart. theta 0.9 keeps the quadtree cheap.\n\n\
         - cohesion: tags make clusters #graph\n- centring stops the drift\n- alpha decays to 0.001, then the layout rests\n\n\
         from [[meeting notes 14 nov]]; background in [[reading list]].\n",
    ),
    (
        "meeting notes 14 nov",
        "# meeting notes 14 nov\n\n1. ship the terminal app beta\n2. vim keys: pick a model in the gallery\n3. handwritten previews look like coloured bands\n   - try a page viewer, or braille ink\n\n\
         next: [[project raven]], [[ideas]].\n",
    ),
    (
        "reading list",
        "# reading list\n\n- the art of unix programming\n- practical vim\n- a philosophy of software design\n- the visual display of quantitative information\n\n\
         related: [[graph layouts]].\n",
    ),
    (
        "ideas",
        "# ideas\n\n- a zen mode for writing\n- open a handwritten page in preview.app\n- which-key popup for the leader key\n\nback to [[welcome to the mockups]].\n",
    ),
];

/// A sample handwritten note: its title and the pages it shows (indices into [`PAGES`]).
pub struct Hnote {
    pub title: &'static str,
    pub pages: &'static [usize],
    pub edited: &'static str,
}

pub const HNOTES: &[Hnote] = &[
    Hnote { title: "lecture 7 · force layouts", pages: &[0, 1, 2], edited: "today" },
    Hnote { title: "meeting with ana", pages: &[1], edited: "yesterday" },
    Hnote { title: "sketches", pages: &[2], edited: "12 nov" },
    Hnote { title: "reading notes", pages: &[0, 2], edited: "3 nov" },
];

/// The pages: what is written on each, line by line, and what is drawn under the text.
pub const PAGES: &[(&str, &[&str], Sketch)] = &[
    (
        "lecture 7 - force layouts",
        &[
            "springs pull linked notes together,",
            "charges push every pair apart.",
            "theta 0.9 keeps the quadtree cheap.",
            "- cohesion: tags make clusters",
            "- centring stops the drift",
            "- alpha decays to 0.001, then rest",
        ],
        Sketch::Graph,
    ),
    (
        "meeting with ana - 14 nov",
        &[
            "1. ship the terminal app beta",
            "2. vim keys? ask the owner",
            "3. hnote previews look like bands",
            "   -> try braille or a page viewer",
            "budget: 120 ms launch, 8 ms frame",
            "next: pick a mockup, then build it",
        ],
        Sketch::Boxes,
    ),
    (
        "sketches",
        &[
            "to do:",
            "( ) zoom to 400%",
            "(x) stroke font",
            "( ) open in preview",
            "sin(x) between 0 and 2 pi:",
        ],
        Sketch::Wave,
    ),
];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Sketch {
    Graph,
    Boxes,
    Wave,
}

pub const PAGE_SIZE: (u32, u32) = (1224, 1584);
/// Where the gallery keeps page `index` in the blob dir.
pub fn page_rel(index: usize) -> String {
    format!("hnotes/mockup/page-{}.png", index + 1)
}

/// One glyph: its advance and its strokes, in x-heights (baseline 0, x-height 1, ascender 2).
type Glyph = (f32, &'static [&'static [(f32, f32)]]);

fn glyph(c: char) -> Glyph {
    match c {
        'a' => (
            0.8,
            &[
                &[(0.6, 0.8), (0.4, 1.0), (0.1, 0.85), (0.0, 0.4), (0.15, 0.0), (0.45, 0.15), (0.6, 0.6)],
                &[(0.6, 1.0), (0.6, 0.1), (0.7, 0.0)],
            ],
        ),
        'b' => (
            0.75,
            &[
                &[(0.0, 2.0), (0.0, 0.0)],
                &[(0.0, 0.6), (0.3, 1.0), (0.6, 0.7), (0.55, 0.2), (0.25, 0.0), (0.0, 0.2)],
            ],
        ),
        'c' => (0.7, &[&[(0.55, 0.85), (0.3, 1.0), (0.05, 0.7), (0.05, 0.25), (0.3, 0.0), (0.6, 0.15)]]),
        'd' => (
            0.8,
            &[
                &[(0.6, 0.7), (0.35, 1.0), (0.05, 0.7), (0.05, 0.25), (0.3, 0.0), (0.6, 0.3)],
                &[(0.6, 2.0), (0.6, 0.1), (0.7, 0.0)],
            ],
        ),
        'e' => (
            0.7,
            &[&[
                (0.05, 0.5),
                (0.55, 0.55),
                (0.5, 0.9),
                (0.3, 1.0),
                (0.05, 0.7),
                (0.05, 0.25),
                (0.3, 0.0),
                (0.6, 0.15),
            ]],
        ),
        'f' => (0.55, &[&[(0.55, 1.9), (0.35, 2.0), (0.2, 1.7), (0.2, 0.0)], &[(0.0, 1.0), (0.45, 1.0)]]),
        'g' => (
            0.8,
            &[
                &[(0.6, 0.7), (0.35, 1.0), (0.05, 0.7), (0.1, 0.25), (0.35, 0.05), (0.6, 0.3)],
                &[(0.6, 1.0), (0.6, -0.6), (0.35, -0.95), (0.05, -0.75)],
            ],
        ),
        'h' => (0.75, &[&[(0.0, 2.0), (0.0, 0.0)], &[(0.0, 0.6), (0.3, 1.0), (0.55, 0.8), (0.6, 0.0)]]),
        'i' => (0.4, &[&[(0.1, 1.0), (0.1, 0.1), (0.2, 0.0)], &[(0.1, 1.4), (0.12, 1.43)]]),
        'j' => (0.45, &[&[(0.3, 1.0), (0.3, -0.7), (0.1, -0.95), (-0.1, -0.8)], &[(0.3, 1.4), (0.32, 1.43)]]),
        'k' => (0.65, &[&[(0.0, 2.0), (0.0, 0.0)], &[(0.5, 1.0), (0.02, 0.45), (0.55, 0.0)]]),
        'l' => (0.35, &[&[(0.05, 2.0), (0.05, 0.15), (0.2, 0.0)]]),
        'm' => (
            1.05,
            &[
                &[(0.0, 1.0), (0.0, 0.0)],
                &[(0.0, 0.65), (0.25, 1.0), (0.45, 0.75), (0.45, 0.0)],
                &[(0.45, 0.65), (0.7, 1.0), (0.9, 0.75), (0.9, 0.0)],
            ],
        ),
        'n' => (0.75, &[&[(0.0, 1.0), (0.0, 0.0)], &[(0.0, 0.6), (0.3, 1.0), (0.55, 0.8), (0.6, 0.0)]]),
        'o' => (
            0.7,
            &[&[(0.3, 1.0), (0.05, 0.75), (0.05, 0.25), (0.3, 0.0), (0.55, 0.25), (0.55, 0.75), (0.3, 1.0)]],
        ),
        'p' => (
            0.75,
            &[
                &[(0.0, 1.0), (0.0, -1.0)],
                &[(0.0, 0.6), (0.3, 1.0), (0.6, 0.7), (0.55, 0.2), (0.25, 0.0), (0.0, 0.2)],
            ],
        ),
        'q' => (
            0.8,
            &[
                &[(0.6, 0.7), (0.35, 1.0), (0.05, 0.7), (0.05, 0.25), (0.3, 0.0), (0.6, 0.3)],
                &[(0.6, 1.0), (0.6, -1.0), (0.75, -0.85)],
            ],
        ),
        'r' => (0.55, &[&[(0.0, 1.0), (0.0, 0.0)], &[(0.0, 0.6), (0.25, 0.95), (0.5, 1.0)]]),
        's' => (
            0.6,
            &[&[
                (0.5, 0.9),
                (0.3, 1.0),
                (0.05, 0.85),
                (0.1, 0.6),
                (0.45, 0.4),
                (0.5, 0.15),
                (0.25, 0.0),
                (0.0, 0.1),
            ]],
        ),
        't' => (0.55, &[&[(0.2, 1.7), (0.2, 0.15), (0.35, 0.0), (0.5, 0.05)], &[(0.0, 1.0), (0.45, 1.0)]]),
        'u' => (
            0.75,
            &[&[(0.0, 1.0), (0.0, 0.25), (0.25, 0.0), (0.55, 0.3)], &[(0.55, 1.0), (0.55, 0.1), (0.65, 0.0)]],
        ),
        'v' => (0.7, &[&[(0.0, 1.0), (0.3, 0.0), (0.6, 1.0)]]),
        'w' => (1.0, &[&[(0.0, 1.0), (0.22, 0.0), (0.45, 0.7), (0.68, 0.0), (0.9, 1.0)]]),
        'x' => (0.65, &[&[(0.0, 1.0), (0.55, 0.0)], &[(0.55, 1.0), (0.0, 0.0)]]),
        'y' => (0.7, &[&[(0.0, 1.0), (0.3, 0.05)], &[(0.6, 1.0), (0.25, -0.6), (0.05, -0.95)]]),
        'z' => (0.7, &[&[(0.0, 1.0), (0.55, 1.0), (0.0, 0.0), (0.6, 0.0)]]),
        '0' => (
            0.7,
            &[&[(0.3, 1.6), (0.05, 1.2), (0.05, 0.4), (0.3, 0.0), (0.55, 0.4), (0.55, 1.2), (0.3, 1.6)]],
        ),
        '1' => (0.5, &[&[(0.05, 1.3), (0.3, 1.6), (0.3, 0.0)]]),
        '2' => (0.7, &[&[(0.05, 1.3), (0.3, 1.6), (0.55, 1.35), (0.5, 1.0), (0.0, 0.0), (0.6, 0.0)]]),
        '3' => (
            0.7,
            &[&[(0.05, 1.45), (0.3, 1.6), (0.55, 1.35), (0.3, 0.85), (0.6, 0.45), (0.35, 0.0), (0.0, 0.15)]],
        ),
        '4' => (0.75, &[&[(0.45, 0.0), (0.45, 1.6), (0.0, 0.5), (0.65, 0.5)]]),
        '5' => (
            0.7,
            &[&[(0.55, 1.6), (0.1, 1.6), (0.05, 0.9), (0.35, 1.0), (0.6, 0.6), (0.4, 0.0), (0.0, 0.15)]],
        ),
        '6' => (
            0.7,
            &[&[(0.5, 1.55), (0.2, 1.3), (0.05, 0.5), (0.3, 0.0), (0.55, 0.4), (0.35, 0.85), (0.05, 0.5)]],
        ),
        '7' => (0.65, &[&[(0.0, 1.6), (0.6, 1.6), (0.2, 0.0)]]),
        '8' => (
            0.7,
            &[&[
                (0.3, 0.85),
                (0.05, 1.25),
                (0.3, 1.6),
                (0.55, 1.25),
                (0.3, 0.85),
                (0.0, 0.4),
                (0.3, 0.0),
                (0.6, 0.4),
                (0.3, 0.85),
            ]],
        ),
        '9' => (
            0.7,
            &[&[(0.55, 1.1), (0.3, 0.75), (0.05, 1.15), (0.3, 1.6), (0.55, 1.2), (0.5, 0.4), (0.2, 0.0)]],
        ),
        '.' => (0.3, &[&[(0.1, 0.0), (0.12, 0.03)]]),
        ',' => (0.3, &[&[(0.12, 0.05), (0.05, -0.3)]]),
        '-' => (0.55, &[&[(0.0, 0.5), (0.4, 0.5)]]),
        ':' => (0.3, &[&[(0.1, 0.0), (0.12, 0.03)], &[(0.1, 0.8), (0.12, 0.83)]]),
        '?' => (
            0.7,
            &[&[(0.05, 1.3), (0.3, 1.6), (0.55, 1.3), (0.3, 0.8), (0.3, 0.5)], &[(0.3, 0.0), (0.32, 0.03)]],
        ),
        '!' => (0.3, &[&[(0.1, 1.6), (0.1, 0.5)], &[(0.1, 0.0), (0.12, 0.03)]]),
        '(' => (0.4, &[&[(0.3, 1.8), (0.05, 0.6), (0.3, -0.6)]]),
        ')' => (0.4, &[&[(0.05, 1.8), (0.3, 0.6), (0.05, -0.6)]]),
        '/' => (0.55, &[&[(0.0, -0.3), (0.5, 1.8)]]),
        '+' => (0.65, &[&[(0.0, 0.6), (0.5, 0.6)], &[(0.25, 0.35), (0.25, 0.85)]]),
        '>' => (0.6, &[&[(0.0, 1.0), (0.45, 0.55), (0.0, 0.1)]]),
        '%' => (
            0.8,
            &[
                &[(0.0, 0.0), (0.6, 1.6)],
                &[(0.1, 1.5), (0.0, 1.3), (0.1, 1.1), (0.2, 1.3), (0.1, 1.5)],
                &[(0.5, 0.4), (0.4, 0.2), (0.5, 0.0), (0.6, 0.2), (0.5, 0.4)],
            ],
        ),
        _ => (0.45, &[]),
    }
}

/// A tiny deterministic generator, so every run draws the same pages.
struct Wobble(u32);

impl Wobble {
    fn next(&mut self) -> f32 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 17;
        self.0 ^= self.0 << 5;
        (self.0 % 10_000) as f32 / 10_000.0 - 0.5
    }
}

/// Ink coverage of a page, 0 (paper) to 1 (ink).
struct Ink {
    width: u32,
    height: u32,
    cover: Vec<f32>,
    radius: f32,
}

impl Ink {
    fn new((width, height): (u32, u32), radius: f32) -> Self {
        Self { width, height, cover: vec![0.0; (width * height) as usize], radius }
    }

    fn segment(&mut self, (ax, ay): (f32, f32), (bx, by): (f32, f32)) {
        let r = self.radius;
        let x0 = (ax.min(bx) - r - 1.0).floor().max(0.0) as u32;
        let x1 = ((ax.max(bx) + r + 1.0).ceil() as u32).min(self.width.saturating_sub(1));
        let y0 = (ay.min(by) - r - 1.0).floor().max(0.0) as u32;
        let y1 = ((ay.max(by) + r + 1.0).ceil() as u32).min(self.height.saturating_sub(1));
        let (dx, dy) = (bx - ax, by - ay);
        let length = (dx * dx + dy * dy).max(1e-6);
        for y in y0..=y1 {
            for x in x0..=x1 {
                let (px, py) = (x as f32 + 0.5, y as f32 + 0.5);
                let t = (((px - ax) * dx + (py - ay) * dy) / length).clamp(0.0, 1.0);
                let (cx, cy) = (ax + t * dx - px, ay + t * dy - py);
                let alpha = (r + 0.5 - (cx * cx + cy * cy).sqrt()).clamp(0.0, 1.0);
                let cell = &mut self.cover[(y * self.width + x) as usize];
                *cell = cell.max(alpha);
            }
        }
    }

    /// A smooth stroke through `points` (Catmull-Rom).
    fn stroke(&mut self, points: &[(f32, f32)]) {
        if points.len() < 2 {
            return;
        }
        let at = |i: isize| points[i.clamp(0, points.len() as isize - 1) as usize];
        let mut last = points[0];
        for i in 0..points.len() as isize - 1 {
            let (p0, p1, p2, p3) = (at(i - 1), at(i), at(i + 1), at(i + 2));
            for step in 1..=8 {
                let t = step as f32 / 8.0;
                let (t2, t3) = (t * t, t * t * t);
                let f = |a: f32, b: f32, c: f32, d: f32| {
                    0.5 * (2.0 * b
                        + (-a + c) * t
                        + (2.0 * a - 5.0 * b + 4.0 * c - d) * t2
                        + (-a + 3.0 * b - 3.0 * c + d) * t3)
                };
                let point = (f(p0.0, p1.0, p2.0, p3.0), f(p0.1, p1.1, p2.1, p3.1));
                self.segment(last, point);
                last = point;
            }
        }
    }

    /// Writes `text` with its baseline at `y`, starting at `x`, letters `size` px high.
    fn write(&mut self, text: &str, x: f32, y: f32, size: f32, wobble: &mut Wobble) -> f32 {
        let slant = 0.18;
        let mut pen = x;
        for c in text.chars().flat_map(char::to_lowercase) {
            let (advance, strokes) = glyph(c);
            let (shift_x, shift_y) = (wobble.next() * 0.08 * size, wobble.next() * 0.1 * size);
            for stroke in strokes {
                let points: Vec<(f32, f32)> = stroke
                    .iter()
                    .map(|&(gx, gy)| {
                        let (jx, jy) = (wobble.next() * 0.05, wobble.next() * 0.05);
                        (pen + shift_x + (gx + jx + (gy + jy) * slant) * size, y + shift_y - (gy + jy) * size)
                    })
                    .collect();
                self.stroke(&points);
            }
            pen += (advance + 0.08) * size;
        }
        pen
    }
}

/// Draws page `index` as an RGB image.
pub fn page(index: usize) -> RgbImage {
    let (title, lines, sketch) = PAGES[index % PAGES.len()];
    let (width, height) = PAGE_SIZE;
    let mut ink = Ink::new(PAGE_SIZE, 1.5);
    let mut wobble = Wobble(0x9e37_79b9 ^ (index as u32 + 1).wrapping_mul(2_654_435_761));
    let margin = 130.0;
    let rule = 56.0;
    // The title, bigger, underlined.
    let end = ink.write(title, margin, 2.0 * rule + 10.0, 30.0, &mut wobble);
    ink.stroke(&[
        (margin - 6.0, 2.0 * rule + 22.0),
        ((margin + end) / 2.0, 2.0 * rule + 25.0),
        (end + 8.0, 2.0 * rule + 20.0),
    ]);
    let mut row = 4.0;
    for line in lines {
        ink.write(line, margin, row * rule - 10.0, 20.0, &mut wobble);
        row += 1.0;
    }
    let top = (row + 1.0) * rule;
    match sketch {
        Sketch::Graph => {
            let nodes = [
                (330.0, top + 120.0),
                (560.0, top + 60.0),
                (760.0, top + 210.0),
                (480.0, top + 300.0),
                (900.0, top + 90.0),
            ];
            for (a, b) in [(0, 1), (1, 2), (0, 3), (3, 2), (1, 4), (2, 4)] {
                ink.stroke(&[nodes[a], nodes[b]]);
            }
            for &(x, y) in &nodes {
                let circle: Vec<(f32, f32)> = (0..=24)
                    .map(|i| {
                        let angle = i as f32 / 24.0 * std::f32::consts::TAU;
                        (x + 26.0 * angle.cos(), y + 26.0 * angle.sin())
                    })
                    .collect();
                ink.stroke(&circle);
            }
            ink.write("q: why does it wobble at 60 fps?", margin, top + 420.0, 20.0, &mut wobble);
        }
        Sketch::Boxes => {
            for (i, label) in ["notes", "index", "graph"].iter().enumerate() {
                let x = margin + 20.0 + i as f32 * 320.0;
                let (y0, y1) = (top + 60.0, top + 170.0);
                ink.stroke(&[(x, y0), (x + 220.0, y0 + 3.0), (x + 218.0, y1), (x - 2.0, y1 - 2.0), (x, y0)]);
                ink.write(label, x + 50.0, top + 125.0, 18.0, &mut wobble);
                if i < 2 {
                    let ay = top + 115.0;
                    ink.stroke(&[(x + 230.0, ay), (x + 310.0, ay)]);
                    ink.stroke(&[(x + 290.0, ay - 12.0), (x + 310.0, ay), (x + 290.0, ay + 12.0)]);
                }
            }
        }
        Sketch::Wave => {
            let (x0, y0) = (margin, top + 200.0);
            ink.stroke(&[(x0, y0), (x0 + 900.0, y0)]);
            ink.stroke(&[(x0, y0 + 150.0), (x0, y0 - 150.0)]);
            let wave: Vec<(f32, f32)> = (0..=64)
                .map(|i| {
                    let t = i as f32 / 64.0;
                    (x0 + t * 860.0, y0 - 120.0 * (t * std::f32::consts::TAU).sin())
                })
                .collect();
            ink.stroke(&wave);
            ink.write("pi", x0 + 420.0, y0 + 40.0, 20.0, &mut wobble);
            ink.write("2 pi", x0 + 840.0, y0 + 40.0, 20.0, &mut wobble);
        }
    }

    let paper = [0xfb, 0xfa, 0xf6];
    let ruled = [0xd8, 0xe2, 0xee];
    let ink_colour = [0x1d, 0x24, 0x33];
    ImageBuffer::from_fn(width, height, |x, y| {
        let mut base = paper;
        if y as f32 > rule * 1.5 && (y as f32 % rule) < 1.5 {
            base = ruled;
        }
        if (x as f32 - (margin - 30.0)).abs() < 1.0 {
            base = [0xf0, 0xc8, 0xc8];
        }
        let alpha = ink.cover[(y * width + x) as usize];
        let mix = |p: u8, i: u8| (f32::from(p) * (1.0 - alpha) + f32::from(i) * alpha).round() as u8;
        Rgb([mix(base[0], ink_colour[0]), mix(base[1], ink_colour[1]), mix(base[2], ink_colour[2])])
    })
}

/// Page `index` as PNG bytes.
pub fn page_png(index: usize) -> Vec<u8> {
    let mut bytes = Vec::new();
    page(index)
        .write_to(&mut std::io::Cursor::new(&mut bytes), image::ImageFormat::Png)
        .expect("a page encodes as png");
    bytes
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_page_is_light_paper_with_thin_dark_ink() {
        let page = page(0);
        assert_eq!(page.dimensions(), PAGE_SIZE);
        let dark = page.pixels().filter(|pixel| pixel.0.iter().all(|&v| v < 0x60)).count();
        let total = (PAGE_SIZE.0 * PAGE_SIZE.1) as usize;
        // Ink, but thin: well under a tenth of the page.
        assert!(dark > total / 400, "too little ink: {dark}");
        assert!(dark < total / 10, "too much ink: {dark}");
    }
}
