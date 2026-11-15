//! CoreGraphics (macOS): `CGPDFDocument` → `CGBitmapContext` → RGBA. A system framework through
//! `objc2-core-graphics`, so nothing is bundled (plan v2 §3).

use objc2_core_foundation::{CFData, CFRetained, CGFloat, CGPoint, CGRect, CGSize};
use objc2_core_graphics::{
    CGBitmapContextCreate, CGBitmapContextCreateImage, CGColorSpace, CGContext, CGDataProvider, CGImage,
    CGImageAlphaInfo, CGInterpolationQuality, CGPDFBox, CGPDFDocument, CGPDFPage,
};

use super::{Document, MAX_WIDTH, PageRenderer, Rendered, height_for};

pub struct CoreGraphics;

impl PageRenderer for CoreGraphics {
    fn name(&self) -> &'static str {
        "coregraphics"
    }

    fn open(&self, pdf: &[u8]) -> Result<Box<dyn Document>, String> {
        let data = CFData::from_bytes(pdf);
        let provider = CGDataProvider::with_cf_data(Some(&data)).ok_or("no data provider")?;
        let document = CGPDFDocument::with_provider(Some(&provider)).ok_or("not a pdf CoreGraphics reads")?;
        if CGPDFDocument::is_encrypted(Some(&document)) && !CGPDFDocument::is_unlocked(Some(&document)) {
            return Err("the pdf is locked".to_owned());
        }
        let pages = CGPDFDocument::number_of_pages(Some(&document));
        if pages == 0 {
            return Err("the pdf has no pages".to_owned());
        }
        Ok(Box::new(Pdf { document, pages: pages as u32 }))
    }
}

struct Pdf {
    document: CFRetained<CGPDFDocument>,
    pages: u32,
}

impl Pdf {
    fn page(&self, page: u32) -> Option<CFRetained<CGPDFPage>> {
        if page == 0 || page > self.pages {
            return None;
        }
        CGPDFDocument::page(Some(&self.document), page as usize)
    }
}

/// The crop box's size in points, turned by the page's rotation.
fn turned_size(page: &CGPDFPage) -> (f64, f64) {
    let rect = CGPDFPage::box_rect(Some(page), CGPDFBox::CropBox);
    let (w, h) = (rect.size.width, rect.size.height);
    if CGPDFPage::rotation_angle(Some(page)).rem_euclid(180) == 90 { (h, w) } else { (w, h) }
}

impl Document for Pdf {
    fn pages(&self) -> Option<u32> {
        Some(self.pages)
    }

    fn page_size(&self, page: u32) -> Option<(f64, f64)> {
        self.page(page).map(|page| turned_size(&page))
    }

    fn render(&self, number: u32, width: u32) -> Result<Rendered, String> {
        let page = self.page(number).ok_or_else(|| format!("there is no page {number}"))?;
        let size = turned_size(&page);
        let width = width.clamp(1, MAX_WIDTH);
        let height = height_for(size, width).min(MAX_WIDTH * 4);
        let space = CGColorSpace::new_device_rgb().ok_or("no rgb colour space")?;
        // The one unsafe call: a null data pointer lets CoreGraphics allocate and own the
        // bitmap (`CGBitmapContextCreate`'s documented contract); nothing else is passed by
        // pointer. RGBA, 8 bits a channel, premultiplied — opaque here, the page is on white.
        #[allow(unsafe_code)]
        let context = unsafe {
            CGBitmapContextCreate(
                std::ptr::null_mut(),
                width as usize,
                height as usize,
                8,
                width as usize * 4,
                Some(&space),
                CGImageAlphaInfo::PremultipliedLast.0,
            )
        }
        .ok_or("no bitmap context")?;
        let c = Some(&*context);
        let full = CGRect {
            origin: CGPoint { x: 0.0, y: 0.0 },
            size: CGSize { width: width as CGFloat, height: height as CGFloat },
        };
        CGContext::set_rgb_fill_color(c, 1.0, 1.0, 1.0, 1.0);
        CGContext::fill_rect(c, full);
        CGContext::set_interpolation_quality(c, CGInterpolationQuality::High);
        // Points → pixels, then the page's own transform at its size in points (which handles
        // the crop box's origin and the rotation; at 1:1 it never has to scale up, which it
        // would refuse to do).
        let scale = f64::from(width) / size.0.max(1.0);
        CGContext::scale_ctm(c, scale, f64::from(height) / size.1.max(1.0));
        let points =
            CGRect { origin: CGPoint { x: 0.0, y: 0.0 }, size: CGSize { width: size.0, height: size.1 } };
        let transform = CGPDFPage::drawing_transform(Some(&page), CGPDFBox::CropBox, points, 0, true);
        CGContext::concat_ctm(c, transform);
        CGContext::clip_to_rect(c, CGPDFPage::box_rect(Some(&page), CGPDFBox::CropBox));
        CGContext::draw_pdf_page(c, Some(&page));
        let image = CGBitmapContextCreateImage(c).ok_or("the page could not be read back")?;
        let provider = CGImage::data_provider(Some(&image)).ok_or("the page has no pixels")?;
        let data = CGDataProvider::data(Some(&provider)).ok_or("the page has no pixels")?.to_vec();
        let stride = CGImage::bytes_per_row(Some(&image));
        let row = width as usize * 4;
        if stride < row || data.len() < stride * height as usize {
            return Err("the page's pixels are not the size asked for".to_owned());
        }
        let mut rgba = Vec::with_capacity(row * height as usize);
        for y in 0..height as usize {
            rgba.extend_from_slice(&data[y * stride..y * stride + row]);
        }
        Ok(Rendered { width, height, rgba })
    }
}
