package reader

import (
	"bytes"
	"image"
	"image/color"
	"image/draw"
	"image/png"
)

// A contact sheet: up to 12 pages as small numbered pictures in one PNG, four to a row, standard library only. A page without a picture is a
// blank tile with a cross; a picture older than the page's ink has an orange border.
const (
	sheetCols   = 4
	sheetMax    = 12
	cellW       = 440
	cellH       = 580
	gap         = 12
	digitScale  = 6
	borderWidth = 5
)

type tile struct {
	Number int
	Img    *image.RGBA // already shrunk to the tile; nil: no picture
	Older  bool
}

var (
	sheetBackground = color.RGBA{0xd9, 0xd9, 0xd9, 0xff}
	paper           = color.RGBA{0xff, 0xff, 0xff, 0xff}
	olderBorder     = color.RGBA{0xf0, 0x8a, 0x1c, 0xff}
	crossColor      = color.RGBA{0xb0, 0xb0, 0xb0, 0xff}
	badgeColor      = color.RGBA{0x20, 0x20, 0x20, 0xff}
)

// buildSheet lays the tiles out and returns the PNG.
func buildSheet(tiles []tile) ([]byte, error) {
	cols := min(sheetCols, len(tiles))
	rows := (len(tiles) + cols - 1) / cols
	sheet := image.NewRGBA(image.Rect(0, 0, cols*cellW+(cols+1)*gap, rows*cellH+(rows+1)*gap))
	draw.Draw(sheet, sheet.Bounds(), image.NewUniform(sheetBackground), image.Point{}, draw.Src)
	for i, t := range tiles {
		min := image.Pt(gap+(i%cols)*(cellW+gap), gap+(i/cols)*(cellH+gap))
		cell := image.Rectangle{Min: min, Max: min.Add(image.Pt(cellW, cellH))}
		drawTile(sheet, cell, t)
	}
	var out bytes.Buffer
	if err := png.Encode(&out, sheet); err != nil {
		return nil, err
	}
	return out.Bytes(), nil
}

func drawTile(sheet *image.RGBA, cell image.Rectangle, t tile) {
	if t.Img == nil {
		draw.Draw(sheet, cell, image.NewUniform(paper), image.Point{}, draw.Src)
		for y := 0; y < cellH; y++ { // the cross
			x := y * cellW / cellH
			sheet.Set(cell.Min.X+x, cell.Min.Y+y, crossColor)
			sheet.Set(cell.Max.X-1-x, cell.Min.Y+y, crossColor)
		}
	} else {
		pic := t.Img
		at := image.Pt(cell.Min.X+(cellW-pic.Bounds().Dx())/2, cell.Min.Y+(cellH-pic.Bounds().Dy())/2)
		box := image.Rectangle{Min: at, Max: at.Add(pic.Bounds().Size())}
		draw.Draw(sheet, box, pic, image.Point{}, draw.Src)
		if t.Older {
			frame(sheet, box, olderBorder)
		}
	}
	drawNumber(sheet, cell.Min.Add(image.Pt(4, 4)), t.Number)
}

func frame(img *image.RGBA, r image.Rectangle, c color.Color) {
	u := image.NewUniform(c)
	draw.Draw(img, image.Rect(r.Min.X, r.Min.Y, r.Max.X, r.Min.Y+borderWidth), u, image.Point{}, draw.Src)
	draw.Draw(img, image.Rect(r.Min.X, r.Max.Y-borderWidth, r.Max.X, r.Max.Y), u, image.Point{}, draw.Src)
	draw.Draw(img, image.Rect(r.Min.X, r.Min.Y, r.Min.X+borderWidth, r.Max.Y), u, image.Point{}, draw.Src)
	draw.Draw(img, image.Rect(r.Max.X-borderWidth, r.Min.Y, r.Max.X, r.Max.Y), u, image.Point{}, draw.Src)
}

// scaleToFit shrinks src (never enlarges) to fit w by h, averaging the source pixels under each new one, on white if it has transparency.
func scaleToFit(src image.Image, w, h int) *image.RGBA {
	b := src.Bounds()
	flat := image.NewRGBA(image.Rect(0, 0, b.Dx(), b.Dy()))
	draw.Draw(flat, flat.Bounds(), image.NewUniform(paper), image.Point{}, draw.Src)
	draw.Draw(flat, flat.Bounds(), src, b.Min, draw.Over)
	sw, sh := flat.Bounds().Dx(), flat.Bounds().Dy()
	dw, dh := sw, sh
	if sw > w || sh > h {
		if sw*h > sh*w { // wider than the cell: width decides
			dw, dh = w, max(1, sh*w/sw)
		} else {
			dw, dh = max(1, sw*h/sh), h
		}
	}
	dst := image.NewRGBA(image.Rect(0, 0, dw, dh))
	for y := 0; y < dh; y++ {
		y0, y1 := y*sh/dh, max(y*sh/dh+1, (y+1)*sh/dh)
		for x := 0; x < dw; x++ {
			x0, x1 := x*sw/dw, max(x*sw/dw+1, (x+1)*sw/dw)
			var r, g, bl, n int
			for sy := y0; sy < y1; sy++ {
				row := flat.Pix[sy*flat.Stride:]
				for sx := x0; sx < x1; sx++ {
					r, g, bl, n = r+int(row[sx*4]), g+int(row[sx*4+1]), bl+int(row[sx*4+2]), n+1
				}
			}
			dst.SetRGBA(x, y, color.RGBA{uint8(r / n), uint8(g / n), uint8(bl / n), 0xff})
		}
	}
	return dst
}

// 3x5 digits, one string of five rows each.
var digits = [10][5]string{
	{"111", "101", "101", "101", "111"}, {"010", "110", "010", "010", "111"}, {"111", "001", "111", "100", "111"},
	{"111", "001", "111", "001", "111"}, {"101", "101", "111", "001", "001"}, {"111", "100", "111", "001", "111"},
	{"111", "100", "111", "101", "111"}, {"111", "001", "001", "001", "001"}, {"111", "101", "111", "101", "111"},
	{"111", "101", "111", "001", "111"},
}

// drawNumber writes n white on a dark badge with its top left at p.
func drawNumber(img *image.RGBA, p image.Point, n int) {
	var ds []int
	for v := n; ; v /= 10 {
		ds = append([]int{v % 10}, ds...)
		if v < 10 {
			break
		}
	}
	const pad = digitScale
	width := len(ds)*4*digitScale - digitScale + 2*pad
	draw.Draw(img, image.Rect(p.X, p.Y, p.X+width, p.Y+5*digitScale+2*pad), image.NewUniform(badgeColor), image.Point{}, draw.Src)
	for i, d := range ds {
		for row, bits := range digits[d] {
			for col, bit := range bits {
				if bit == '1' {
					x, y := p.X+pad+(i*4+col)*digitScale, p.Y+pad+row*digitScale
					draw.Draw(img, image.Rect(x, y, x+digitScale, y+digitScale), image.NewUniform(paper), image.Point{}, draw.Src)
				}
			}
		}
	}
}
