export const CG_SOURCE = `
typedef struct { double x, y, w, h; } Rect;
typedef struct { double a, b, c, d, tx, ty; } Xform;
extern void *dlopen(const char *, int);
extern void *dlsym(void *, const char *);
static void *cg = 0, *cf = 0;
static void load(void) {
  if (!cg) {
    cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", 1);
    cf = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", 1);
  }
}
static void *sym(void *lib, const char *name) { return lib ? dlsym(lib, name) : 0; }
typedef void *(*F_data)(void *, const unsigned char *, long);
typedef void *(*F_p_p)(void *);
typedef void (*F_v_p)(void *);
typedef int (*F_i_p)(void *);
typedef unsigned long (*F_n_p)(void *);
typedef void *(*F_page)(void *, unsigned long);
typedef Rect (*F_box)(void *, int);
typedef Xform (*F_xform)(void *, int, Rect, int, int);
typedef void *(*F_space)(void);
typedef void *(*F_ctx)(void *, unsigned long, unsigned long, unsigned long, unsigned long, void *, unsigned int);
typedef void (*F_fill)(void *, double, double, double, double);
typedef void (*F_rect)(void *, Rect);
typedef void (*F_qual)(void *, int);
typedef void (*F_scale)(void *, double, double);
typedef void (*F_concat)(void *, Xform);
typedef void (*F_draw)(void *, void *);
int rv_ready(void) { load(); return cg != 0 && cf != 0; }
void *rv_open(const unsigned char *bytes, long len) {
  load();
  if (!cg || !cf) return 0;
  void *data = ((F_data)sym(cf, "CFDataCreate"))(0, bytes, len);
  if (!data) return 0;
  void *provider = ((F_p_p)sym(cg, "CGDataProviderCreateWithCFData"))(data);
  ((F_v_p)sym(cf, "CFRelease"))(data);
  if (!provider) return 0;
  void *doc = ((F_p_p)sym(cg, "CGPDFDocumentCreateWithProvider"))(provider);
  ((F_v_p)sym(cg, "CGDataProviderRelease"))(provider);
  return doc;
}
int rv_locked(void *doc) {
  return ((F_i_p)sym(cg, "CGPDFDocumentIsEncrypted"))(doc) && !((F_i_p)sym(cg, "CGPDFDocumentIsUnlocked"))(doc);
}
long rv_pages(void *doc) { return (long)((F_n_p)sym(cg, "CGPDFDocumentGetNumberOfPages"))(doc); }
void rv_close(void *doc) { ((F_v_p)sym(cg, "CGPDFDocumentRelease"))(doc); }
static void *page_of(void *doc, long n) { return ((F_page)sym(cg, "CGPDFDocumentGetPage"))(doc, (unsigned long)n); }
static void turned(void *page, double *w, double *h) {
  Rect r = ((F_box)sym(cg, "CGPDFPageGetBoxRect"))(page, 1);
  int angle = ((F_i_p)sym(cg, "CGPDFPageGetRotationAngle"))(page);
  int m = ((angle % 180) + 180) % 180;
  if (m == 90) { *w = r.h; *h = r.w; } else { *w = r.w; *h = r.h; }
}
double rv_size(void *doc, long n, int which) {
  void *page = page_of(doc, n);
  if (!page) return -1;
  double w, h;
  turned(page, &w, &h);
  return which == 0 ? w : h;
}
int rv_render(void *doc, long n, long width, long height, unsigned char *out) {
  void *page = page_of(doc, n);
  if (!page) return 1;
  double w, h;
  turned(page, &w, &h);
  void *space = ((F_space)sym(cg, "CGColorSpaceCreateDeviceRGB"))();
  if (!space) return 2;
  void *c = ((F_ctx)sym(cg, "CGBitmapContextCreate"))(out, (unsigned long)width, (unsigned long)height, 8, (unsigned long)width * 4, space, 1);
  ((F_v_p)sym(cg, "CGColorSpaceRelease"))(space);
  if (!c) return 3;
  Rect full = { 0, 0, (double)width, (double)height };
  ((F_fill)sym(cg, "CGContextSetRGBFillColor"))(c, 1, 1, 1, 1);
  ((F_rect)sym(cg, "CGContextFillRect"))(c, full);
  ((F_qual)sym(cg, "CGContextSetInterpolationQuality"))(c, 3);
  double sx = (double)width / (w > 1 ? w : 1);
  double sy = (double)height / (h > 1 ? h : 1);
  ((F_scale)sym(cg, "CGContextScaleCTM"))(c, sx, sy);
  Rect points = { 0, 0, w, h };
  Xform t = ((F_xform)sym(cg, "CGPDFPageGetDrawingTransform"))(page, 1, points, 0, 1);
  ((F_concat)sym(cg, "CGContextConcatCTM"))(c, t);
  Rect crop = ((F_box)sym(cg, "CGPDFPageGetBoxRect"))(page, 1);
  ((F_rect)sym(cg, "CGContextClipToRect"))(c, crop);
  ((F_draw)sym(cg, "CGContextDrawPDFPage"))(c, page);
  ((F_v_p)sym(cg, "CGContextFlush"))(c);
  ((F_v_p)sym(cg, "CGContextRelease"))(c);
  return 0;
}
`;
