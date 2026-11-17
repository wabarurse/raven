//! A small PDF made byte by byte, for tests and the perf suite: every page is 300 × 400 points
//! with ink where a test can look for it.
//!
//! Page `n` (from 1) has, in top-down pixels at 1 px per point:
//! - a black 60 × 60 square at x = [`square_x`]`(n)`, y = 40…100;
//! - a red bar at x = 20…280, y = 350…380;
//! - the text `page n token-n` (Helvetica 18) on the baseline y = 200 — what the text layer reads.

/// Points of a page: width, height.
pub const PAGE: (u32, u32) = (300, 400);
/// Top and bottom of the black square, top-down.
pub const SQUARE_Y: (u32, u32) = (40, 100);
/// The red bar, top-down: x from, x to, y from, y to.
pub const BAR: (u32, u32, u32, u32) = (20, 280, 350, 380);

/// Where page `n`'s square starts (it moves from page to page so a test can tell them apart).
pub fn square_x(page: u32) -> u32 {
    20 + 50 * ((page.max(1) - 1) % 4)
}

/// The words of page `n`'s text layer.
pub fn token(page: u32) -> String {
    format!("token-{page}")
}

/// A PDF of `pages` pages.
pub fn pdf(pages: u32) -> Vec<u8> {
    let pages = pages.max(1);
    let mut objects: Vec<String> = Vec::new();
    // 1 catalog, 2 page tree, 3 font, then a page and its contents for each page.
    objects.push("<< /Type /Catalog /Pages 2 0 R >>".to_owned());
    let kids: Vec<String> = (0..pages).map(|i| format!("{} 0 R", 4 + i * 2)).collect();
    objects.push(format!("<< /Type /Pages /Kids [{}] /Count {pages} >>", kids.join(" ")));
    objects
        .push("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>".to_owned());
    for n in 1..=pages {
        let contents = 5 + (n - 1) * 2;
        objects.push(format!(
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {} {}] /Resources << /Font << /F1 3 0 R >> >> /Contents {contents} 0 R >>",
            PAGE.0, PAGE.1
        ));
        let (_, bottom) = SQUARE_Y;
        let (bx0, bx1, by0, by1) = BAR;
        let stream = format!(
            "0 0 0 rg\n{} {} 60 60 re f\n1 0 0 rg\n{bx0} {} {} {} re f\n0 0 0 rg\nBT /F1 18 Tf 20 {} Td (page {n} {}) Tj ET\n",
            square_x(n),
            PAGE.1 - bottom,
            PAGE.1 - by1,
            bx1 - bx0,
            by1 - by0,
            PAGE.1 - 200,
            token(n),
        );
        objects.push(format!("<< /Length {} >>\nstream\n{stream}endstream", stream.len()));
    }
    let mut out = b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n".to_vec();
    let mut offsets = Vec::new();
    for (index, object) in objects.iter().enumerate() {
        offsets.push(out.len());
        out.extend_from_slice(format!("{} 0 obj\n{object}\nendobj\n", index + 1).as_bytes());
    }
    let xref = out.len();
    out.extend_from_slice(format!("xref\n0 {}\n0000000000 65535 f \n", objects.len() + 1).as_bytes());
    for offset in offsets {
        out.extend_from_slice(format!("{offset:010} 00000 n \n").as_bytes());
    }
    out.extend_from_slice(
        format!("trailer\n<< /Size {} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n", objects.len() + 1)
            .as_bytes(),
    );
    out
}
