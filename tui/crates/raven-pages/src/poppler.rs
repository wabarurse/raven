//! poppler's `pdftoppm` (plan v2 §3: the Linux path, `pdftoppm -f N -l N -scale-to-x W -png`),
//! with `pdfinfo` for the page count and sizes. Each page is a process; the PDF is written to a
//! temp file once, when it is opened.

use std::path::PathBuf;
use std::process::{Command, Stdio};

use super::{Document, MAX_WIDTH, PageRenderer, Rendered, on_path, on_white};

#[derive(Default)]
pub struct Poppler {
    /// Where the programs are; `PATH` when `None` (tests point it at a stand-in).
    pub dir: Option<PathBuf>,
}

impl Poppler {
    fn program(&self, name: &str) -> PathBuf {
        self.dir.as_ref().map_or_else(|| PathBuf::from(name), |dir| dir.join(name))
    }
}

/// `Pages:` and every `Page    N size: W x H pts (rotated R degrees)` of `pdfinfo -f 1 -l N`.
pub fn parse_info(text: &str) -> (Option<u32>, Vec<(f64, f64)>) {
    let mut pages = None;
    let mut sizes = Vec::new();
    for line in text.lines() {
        if let Some(rest) = line.strip_prefix("Pages:") {
            pages = rest.trim().parse().ok();
        } else if line.starts_with("Page ")
            && let Some((_, rest)) = line.split_once("size:")
        {
            let mut words = rest.split_whitespace();
            let w: Option<f64> = words.next().and_then(|w| w.parse().ok());
            let h: Option<f64> = words.nth(1).and_then(|h| h.parse().ok());
            let rotated = rest
                .split_once("rotated")
                .and_then(|(_, r)| r.split_whitespace().next()?.parse::<i32>().ok())
                .unwrap_or(0);
            if let (Some(w), Some(h)) = (w, h) {
                sizes.push(if rotated.rem_euclid(180) == 90 { (h, w) } else { (w, h) });
            }
        }
    }
    (pages, sizes)
}

impl PageRenderer for Poppler {
    fn name(&self) -> &'static str {
        "pdftoppm"
    }

    fn open(&self, pdf: &[u8]) -> Result<Box<dyn Document>, String> {
        let pdftoppm = self.program("pdftoppm");
        if self.dir.is_none() && !on_path("pdftoppm") {
            return Err("pdftoppm is not installed".to_owned());
        }
        let mut file = tempfile::Builder::new()
            .prefix("raven-page-")
            .suffix(".pdf")
            .tempfile()
            .map_err(|error| error.to_string())?;
        std::io::Write::write_all(&mut file, pdf).map_err(|error| error.to_string())?;
        let info = Command::new(self.program("pdfinfo"))
            .args(["-f", "1", "-l", "100000"])
            .arg(file.path())
            .stdin(Stdio::null())
            .stderr(Stdio::null())
            .output()
            .ok()
            .filter(|out| out.status.success())
            .map(|out| String::from_utf8_lossy(&out.stdout).into_owned())
            .unwrap_or_default();
        let (pages, sizes) = parse_info(&info);
        Ok(Box::new(PopplerPdf { pdftoppm, file, pages, sizes }))
    }
}

struct PopplerPdf {
    pdftoppm: PathBuf,
    file: tempfile::NamedTempFile,
    pages: Option<u32>,
    sizes: Vec<(f64, f64)>,
}

impl Document for PopplerPdf {
    fn pages(&self) -> Option<u32> {
        self.pages.or_else(|| (!self.sizes.is_empty()).then_some(self.sizes.len() as u32))
    }

    fn page_size(&self, page: u32) -> Option<(f64, f64)> {
        self.sizes.get(page.checked_sub(1)? as usize).copied()
    }

    fn render(&self, page: u32, width: u32) -> Result<Rendered, String> {
        let width = width.clamp(1, MAX_WIDTH);
        let out = tempfile::tempdir().map_err(|error| error.to_string())?;
        let prefix = out.path().join("page");
        let n = page.to_string();
        let status = Command::new(&self.pdftoppm)
            .args([
                "-f",
                &n,
                "-l",
                &n,
                "-scale-to-x",
                &width.to_string(),
                "-scale-to-y",
                "-1",
                "-png",
                "-singlefile",
            ])
            .arg(self.file.path())
            .arg(&prefix)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .map_err(|error| format!("pdftoppm did not run: {error}"))?;
        if !status.success() {
            return Err(format!("pdftoppm could not render page {page}"));
        }
        let png = std::fs::read(prefix.with_extension("png")).map_err(|error| error.to_string())?;
        let image = image::load_from_memory(&png).map_err(|error| error.to_string())?;
        Ok(on_white(image))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pdfinfo_gives_pages_and_turned_sizes() {
        let text = "Title: x\nPages:          3\nPage    1 size: 612 x 792 pts (letter)\nPage    1 rot:  0\n\
                    Page    2 size: 300 x 400 pts\nPage    3 size: 300 x 400 pts (rotated 90 degrees)\n";
        let (pages, sizes) = parse_info(text);
        assert_eq!(pages, Some(3));
        assert_eq!(sizes, [(612.0, 792.0), (300.0, 400.0), (400.0, 300.0)]);
    }
}
