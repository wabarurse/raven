//! PDF pages as pixels (plan v2 §3, V6).
//!
//! A [`PageRenderer`] opens a PDF's bytes into a [`Document`], which renders one page at a time
//! to RGBA at a width in pixels (the terminal's cells × its cell width, so the graphics protocol
//! never rescales). The renderers, in the order [`chain`] tries them:
//!
//! - [`coregraphics`] (macOS): `CGPDFDocument` → a `CGBitmapContext`, a system framework, so
//!   nothing is bundled. Measured by the planner at 4–9 ms a page at 600–1 200 px.
//! - [`poppler`]: `pdftoppm` (and `pdfinfo` for the page count and sizes) when on `PATH` — the
//!   Linux path, and the one used where CoreGraphics refuses a file.
//! - [`quicklook`] (macOS): `qlmanage -t`, the no-code last resort. It only ever renders page 1.
//!
//! When none of them can, the caller shows the PDF's text layer instead (v1's reader).
//!
//! Nothing here keeps state between calls besides the open document; caching is the caller's.

pub mod fixture;
pub mod poppler;
pub mod quicklook;

#[cfg(target_os = "macos")]
pub mod coregraphics;

/// One rendered page: `width × height` pixels, RGBA, rows top-down, opaque (pages are drawn on
/// white).
#[derive(Clone, PartialEq, Eq)]
pub struct Rendered {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

impl std::fmt::Debug for Rendered {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Rendered({}×{})", self.width, self.height)
    }
}

impl Rendered {
    /// The pixel at `(x, y)`.
    pub fn at(&self, x: u32, y: u32) -> [u8; 4] {
        let i = ((y * self.width + x) * 4) as usize;
        [self.rgba[i], self.rgba[i + 1], self.rgba[i + 2], self.rgba[i + 3]]
    }
}

/// An open PDF.
pub trait Document {
    /// How many pages it has, when the renderer can tell.
    fn pages(&self) -> Option<u32>;
    /// A page's size in points (after its rotation), pages from 1.
    fn page_size(&self, page: u32) -> Option<(f64, f64)>;
    /// Page `page` (from 1) at `width` pixels wide; the height keeps the page's proportions.
    fn render(&self, page: u32, width: u32) -> Result<Rendered, String>;
}

pub trait PageRenderer {
    /// As settings and messages name it: `coregraphics`, `pdftoppm`, `qlmanage`.
    fn name(&self) -> &'static str;
    fn open(&self, pdf: &[u8]) -> Result<Box<dyn Document>, String>;
}

/// The widest page rendered, whatever the zoom: a 10 000 px page is 400 MB of RGBA.
pub const MAX_WIDTH: u32 = 4096;

/// Every renderer of this platform, best first. `only` keeps the one of that name
/// (`RAVEN_TUI_PDF_RENDERER`; `none` keeps none, so the text layer is shown).
pub fn chain(only: Option<&str>) -> Vec<Box<dyn PageRenderer>> {
    let all: Vec<Box<dyn PageRenderer>> = vec![
        #[cfg(target_os = "macos")]
        Box::new(coregraphics::CoreGraphics),
        Box::new(poppler::Poppler::default()),
        #[cfg(target_os = "macos")]
        Box::new(quicklook::QuickLook::default()),
    ];
    match only {
        Some(name) => all.into_iter().filter(|renderer| renderer.name() == name).collect(),
        None => all,
    }
}

/// Opens `pdf` with the first renderer that takes it: its name and the document.
pub fn open(
    chain: &[Box<dyn PageRenderer>],
    pdf: &[u8],
) -> Result<(&'static str, Box<dyn Document>), String> {
    let mut why = Vec::new();
    for renderer in chain {
        match renderer.open(pdf) {
            Ok(document) => return Ok((renderer.name(), document)),
            Err(error) => why.push(format!("{}: {error}", renderer.name())),
        }
    }
    if why.is_empty() {
        return Err("no pdf renderer on this system".to_owned());
    }
    Err(why.join("; "))
}

/// The height in pixels of a page `size` points rendered at `width` pixels.
pub fn height_for(size: (f64, f64), width: u32) -> u32 {
    if size.0 <= 0.0 {
        return width;
    }
    ((size.1 * f64::from(width) / size.0).round() as u32).max(1)
}

/// RGBA from any decoded picture, flattened on white (a transparent PNG from a tool).
pub(crate) fn on_white(image: image::DynamicImage) -> Rendered {
    let mut rgba = image.to_rgba8();
    for pixel in rgba.pixels_mut() {
        let a = u32::from(pixel[3]);
        if a < 255 {
            for c in 0..3 {
                pixel[c] = ((u32::from(pixel[c]) * a + 255 * (255 - a)) / 255) as u8;
            }
            pixel[3] = 255;
        }
    }
    Rendered { width: rgba.width(), height: rgba.height(), rgba: rgba.into_raw() }
}

/// Whether a program is on `PATH`.
pub(crate) fn on_path(program: &str) -> bool {
    std::env::var_os("PATH")
        .is_some_and(|path| std::env::split_paths(&path).any(|dir| dir.join(program).is_file()))
}
