//! `qlmanage -t` (macOS): the last resort for a PDF neither CoreGraphics nor poppler renders.
//! It writes a thumbnail of page 1 only (it always renders page 1, plan v2 §3) and costs a
//! process a call; it opens no window.

use std::path::PathBuf;
use std::process::{Command, Stdio};

use super::{Document, MAX_WIDTH, PageRenderer, Rendered, on_white};

#[derive(Default)]
pub struct QuickLook {
    /// The program; `/usr/bin/qlmanage` when `None`.
    pub program: Option<PathBuf>,
}

impl PageRenderer for QuickLook {
    fn name(&self) -> &'static str {
        "qlmanage"
    }

    fn open(&self, pdf: &[u8]) -> Result<Box<dyn Document>, String> {
        let program = self.program.clone().unwrap_or_else(|| PathBuf::from("/usr/bin/qlmanage"));
        if !program.is_file() {
            return Err("qlmanage is not here".to_owned());
        }
        let dir = tempfile::tempdir().map_err(|error| error.to_string())?;
        let path = dir.path().join("page.pdf");
        std::fs::write(&path, pdf).map_err(|error| error.to_string())?;
        Ok(Box::new(Thumbnail { program, dir, path }))
    }
}

struct Thumbnail {
    program: PathBuf,
    dir: tempfile::TempDir,
    path: PathBuf,
}

impl Document for Thumbnail {
    fn pages(&self) -> Option<u32> {
        None
    }

    fn page_size(&self, _: u32) -> Option<(f64, f64)> {
        None
    }

    fn render(&self, page: u32, width: u32) -> Result<Rendered, String> {
        if page != 1 {
            return Err("only page 1 can be shown without a pdf renderer".to_owned());
        }
        let size = width.clamp(1, MAX_WIDTH).to_string();
        let status = Command::new(&self.program)
            .args(["-t", "-s", &size, "-o"])
            .arg(self.dir.path())
            .arg(&self.path)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .map_err(|error| format!("qlmanage did not run: {error}"))?;
        let png = self.dir.path().join("page.pdf.png");
        if !status.success() || !png.is_file() {
            return Err("qlmanage made no thumbnail".to_owned());
        }
        let bytes = std::fs::read(&png).map_err(|error| error.to_string())?;
        let _ = std::fs::remove_file(&png);
        Ok(on_white(image::load_from_memory(&bytes).map_err(|error| error.to_string())?))
    }
}
