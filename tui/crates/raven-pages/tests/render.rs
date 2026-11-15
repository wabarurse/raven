//! Page N of a fixture PDF renders with ink where it is expected (plan v2 V6 acceptance: pixel
//! assertions on the RGBA), with every renderer this machine has.

use raven_pages::fixture::{self, BAR, PAGE, SQUARE_Y, square_x};
use raven_pages::{PageRenderer, Rendered, chain, open};

fn dark(px: [u8; 4]) -> bool {
    px[0] < 60 && px[1] < 60 && px[2] < 60
}
fn white(px: [u8; 4]) -> bool {
    px[0] > 230 && px[1] > 230 && px[2] > 230
}
fn red(px: [u8; 4]) -> bool {
    px[0] > 200 && px[1] < 60 && px[2] < 60
}

/// Checks page `n` rendered at `width` px: the square, the bar, white paper around them.
fn check(page: &Rendered, n: u32, width: u32) {
    let s = f64::from(width) / f64::from(PAGE.0);
    let at = |x: u32, y: u32| page.at((f64::from(x) * s) as u32, (f64::from(y) * s) as u32);
    assert_eq!(page.width, width);
    assert_eq!(page.height, (f64::from(PAGE.1) * s).round() as u32, "proportions kept");
    let (top, bottom) = SQUARE_Y;
    let middle = (top + bottom) / 2;
    let x = square_x(n);
    assert!(dark(at(x + 30, middle)), "page {n}: the square's middle is ink: {:?}", at(x + 30, middle));
    assert!(dark(at(x + 5, top + 5)) && dark(at(x + 55, bottom - 5)), "page {n}: its corners too");
    assert!(white(at(x + 30, top - 10)) && white(at(x + 30, bottom + 10)), "page {n}: paper above and below");
    // Where the square of every other page would be is paper.
    for other in 1..=4 {
        let ox = square_x(other);
        if ox != x {
            assert!(white(at(ox + 30, middle)), "page {n}: no square at page {other}'s place");
        }
    }
    let (bx0, bx1, by0, by1) = BAR;
    let bar = at((bx0 + bx1) / 2, (by0 + by1) / 2);
    assert!(red(bar), "page {n}: the bar is red: {bar:?}");
    assert!(white(at(5, 5)) && white(at(295, 395)), "page {n}: the corners are paper");
    assert!(page.rgba.chunks(4).all(|px| px[3] == 255), "opaque");
}

fn renderers() -> Vec<Box<dyn PageRenderer>> {
    chain(None).into_iter().filter(|renderer| renderer.name() != "qlmanage").collect()
}

#[test]
fn every_page_renders_with_its_ink_where_it_belongs() {
    let pdf = fixture::pdf(5);
    let mut tried = Vec::new();
    for renderer in renderers() {
        let Ok(document) = renderer.open(&pdf) else { continue };
        tried.push(renderer.name());
        assert_eq!(document.pages(), Some(5), "{}", renderer.name());
        assert_eq!(document.page_size(2), Some((300.0, 400.0)), "{}", renderer.name());
        for n in 1..=5 {
            check(&document.render(n, 300).expect("page renders"), n, 300);
        }
        // Zoom re-renders at the new width: sharp, not scaled.
        check(&document.render(3, 600).expect("page renders"), 3, 600);
        check(&document.render(3, 1200).expect("page renders"), 3, 1200);
        assert!(document.render(6, 300).is_err(), "{}: no page 6", renderer.name());
    }
    if cfg!(target_os = "macos") {
        assert!(tried.contains(&"coregraphics"), "CoreGraphics is always there on macOS: {tried:?}");
    }
    assert!(!tried.is_empty(), "some renderer rendered");
    println!("renderers checked: {tried:?}");
}

#[test]
fn the_chain_takes_the_first_renderer_that_opens_the_file() {
    let (name, document) = open(&chain(None), &fixture::pdf(2)).expect("opens");
    if cfg!(target_os = "macos") {
        assert_eq!(name, "coregraphics");
    }
    assert_eq!(document.pages(), Some(2));
    assert!(open(&chain(Some("none")), &fixture::pdf(1)).is_err(), "no renderer: the text layer is shown");
    let refused = open(&chain(Some("coregraphics")), b"not a pdf at all");
    assert!(refused.is_err());
}

#[cfg(target_os = "macos")]
#[test]
fn a_page_renders_within_the_budget() {
    // Plan v2 §7 budget: a PDF page at 1 200 px within 30 ms (measured 4–9 ms by the planner).
    // A test build is not the perf suite's release build, so this is a loose guard;
    // `test:tui:perf` holds the real number.
    let pdf = fixture::pdf(4);
    let document = raven_pages::coregraphics::CoreGraphics.open(&pdf).expect("opens");
    let started = std::time::Instant::now();
    for n in 1..=4 {
        document.render(n, 1200).expect("renders");
    }
    let each = started.elapsed().as_secs_f64() * 1000.0 / 4.0;
    println!("coregraphics: {each:.1} ms a page at 1200 px");
    assert!(each < 120.0, "{each:.1} ms a page");
}

#[cfg(target_os = "macos")]
#[test]
fn quick_look_renders_page_one_only() {
    let renderer = raven_pages::quicklook::QuickLook::default();
    let document = renderer.open(&fixture::pdf(3)).expect("qlmanage is part of macOS");
    let page = document.render(1, 300).expect("a thumbnail of page 1");
    // A thumbnail is at most 300 px on its long side; the square is still where it was.
    let s = f64::from(page.height) / f64::from(PAGE.1);
    let at = |x: u32, y: u32| page.at((f64::from(x) * s) as u32, (f64::from(y) * s) as u32);
    let middle = at(square_x(1) + 30, 70);
    assert!(dark(middle), "{middle:?}");
    assert!(document.render(2, 300).is_err(), "only page 1");
}
