//! The desktop's one dark token set (S11), as terminal colours. The values are the
//! `--workspace-*` tokens of `shared/ui/src/styles/workspace.css`; a terminal without 24-bit
//! colour gets the nearest entry of the 256-colour palette.
//!
//! No background of its own (owner 2026-11-16): every page, popup and row is on the terminal's
//! own background (`Color::Reset`); only the selection (the selected row, selected text, a find
//! match, `==highlight==`) paints one. `bg` and `panel` stay names for "the ground", so code
//! reads the same, and are always `Reset`.

use ratatui::style::{Color, Modifier, Style};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Theme {
    /// Behind everything: the terminal's own background (`Color::Reset`).
    pub bg: Color,
    /// Behind popups and code: the terminal's own background too.
    pub panel: Color,
    /// `--workspace-hover`: the selected row.
    pub hover: Color,
    /// `--workspace-text`.
    pub text: Color,
    /// `--workspace-muted`: status bar, marks, hints.
    pub muted: Color,
    /// `--workspace-border`.
    pub border: Color,
    /// `--workspace-accent`: links, buttons, the focus mark.
    pub accent: Color,
    /// `--destructive`: errors.
    pub danger: Color,
    /// Behind selected text: the accent at 30 % over the background.
    pub selection: Color,
    /// `syntax.code` of the editor theme (`editorTheme.ts`): inline code and code blocks. Their
    /// background is `panel` (`syntax.codeBackground`).
    pub code: Color,
    /// Behind `==highlighted==` text: `syntax.highlightBackground` over the background.
    pub highlight: Color,
    /// Behind a find match: CodeMirror's `.cm-searchMatch` over the background.
    pub find: Color,
    /// `#`, `##`, `###` (owner 2026-11-16: "#=strong purple ##=lighter purple ###=light purple
    /// but not too light, there just needs to be distinction"): bold, three purples from the
    /// accent ([`HEADINGS_DARK`]; [`HEADINGS_LIGHT`] on a light terminal).
    pub headings: [Color; 3],
    /// Whether the terminal takes 24-bit colours (code tokens are mapped to the palette otherwise).
    truecolor: bool,
}

/// The heading purples on a dark terminal: the accent (violet-400 `#a88bfa`), then lighter
/// steps that keep their colour (never near the body text's grey `#dadada`). In the 256-colour
/// palette they are 141 `#af87ff`, 147 `#afafff`, 183 `#d7afff`.
pub const HEADINGS_DARK: [(u8, u8, u8); 3] = [(0xa8, 0x8b, 0xfa), (0xbf, 0xa6, 0xfd), (0xd4, 0xc2, 0xff)];
/// On a light terminal the order turns round so `###` still reads on white: violet-700, -600,
/// then a lighter violet (256: 56 `#5f00d7`, 99 `#875fff`, 141 `#af87ff`).
pub const HEADINGS_LIGHT: [(u8, u8, u8); 3] = [(0x6d, 0x28, 0xd9), (0x7c, 0x3a, 0xed), (0x9d, 0x74, 0xf7)];

/// Whether `COLORFGBG` (set by rxvt, Konsole, iTerm2 and others: `fg;bg`, the colours as
/// palette numbers) says the background is light. Ghostty and kitty do not set it: dark.
pub fn light_background(colorfgbg: Option<&str>) -> bool {
    colorfgbg
        .and_then(|value| value.rsplit(';').next())
        .and_then(|bg| bg.trim().parse::<u8>().ok())
        .is_some_and(|bg| bg == 7 || (bg >= 9 && bg != 8 && bg <= 15))
}

const TOKENS: [(u8, u8, u8); 12] = [
    (0x1e, 0x1e, 0x1e),
    (0x26, 0x26, 0x26),
    (0x33, 0x33, 0x33),
    (0xda, 0xda, 0xda),
    (0x99, 0x99, 0x99),
    (0x30, 0x30, 0x30),
    (0xa8, 0x8b, 0xfa),
    (0xdc, 0x26, 0x26),
    (0x47, 0x3f, 0x60),
    (0xcc, 0xcc, 0xcc),
    (0x4a, 0x40, 0x1f),
    (0x3b, 0x4c, 0x6d),
];

impl Theme {
    fn with(truecolor: bool, color: impl Fn((u8, u8, u8)) -> Color) -> Self {
        let color = &color;
        let [_bg, _panel, hover, text, muted, border, accent, danger, selection, code, highlight, find] =
            TOKENS.map(color);
        Self {
            bg: Color::Reset,
            panel: Color::Reset,
            hover,
            text,
            muted,
            border,
            accent,
            danger,
            selection,
            code,
            highlight,
            find,
            headings: HEADINGS_DARK.map(&color),
            truecolor,
        }
    }

    /// The heading purples for a light terminal ([`HEADINGS_LIGHT`]).
    pub fn on_light_background(mut self) -> Self {
        self.headings = HEADINGS_LIGHT.map(|rgb| self.rgb(rgb));
        self
    }

    pub fn truecolor() -> Self {
        Self::with(true, |(r, g, b)| Color::Rgb(r, g, b))
    }

    pub fn indexed() -> Self {
        Self::with(false, |rgb| Color::Indexed(nearest_256(rgb)))
    }

    /// A colour that is not one of the tokens (a code token from the syntax theme), as this
    /// terminal can show it.
    pub fn rgb(&self, (r, g, b): (u8, u8, u8)) -> Color {
        if self.truecolor { Color::Rgb(r, g, b) } else { Color::Indexed(nearest_256((r, g, b))) }
    }

    /// 24-bit colour when `COLORTERM` says the terminal has it, the 256-colour palette otherwise.
    pub fn detect(colorterm: Option<&str>) -> Self {
        match colorterm {
            Some(value) if value.contains("truecolor") || value.contains("24bit") => Self::truecolor(),
            _ => Self::indexed(),
        }
    }

    /// Whether colours go out as 24-bit.
    pub fn is_truecolor(&self) -> bool {
        self.truecolor
    }

    /// The last step of a frame on a terminal without 24-bit colour: any colour still written
    /// as RGB (a half-block picture's pixels, which `ratatui-image` paints as RGB) becomes its
    /// nearest palette entry, so nothing on screen is sent as `38;2` / `48;2` to a terminal that
    /// would show it wrong. Nothing to do with 24-bit colour.
    pub fn fit(&self, buffer: &mut ratatui::buffer::Buffer) {
        if self.truecolor {
            return;
        }
        let fit = |color: &mut Color| {
            if let Color::Rgb(r, g, b) = *color {
                *color = Color::Indexed(nearest_256((r, g, b)));
            }
        };
        for cell in &mut buffer.content {
            fit(&mut cell.fg);
            fit(&mut cell.bg);
            fit(&mut cell.underline_color);
        }
    }

    /// Text on the note background.
    pub fn base(&self) -> Style {
        Style::new().fg(self.text).bg(self.bg)
    }

    pub fn muted(&self) -> Style {
        Style::new().fg(self.muted).bg(self.bg)
    }

    /// Text on the explorer background.
    pub fn panel(&self) -> Style {
        Style::new().fg(self.text).bg(self.panel)
    }

    pub fn title(&self) -> Style {
        self.base().add_modifier(Modifier::BOLD)
    }
}

/// The closest colour of the xterm 256 palette (the 6×6×6 cube and the 24 greys; the first 16
/// are skipped because terminals remap them).
fn nearest_256((r, g, b): (u8, u8, u8)) -> u8 {
    const STEPS: [u8; 6] = [0, 95, 135, 175, 215, 255];
    let distance = |(x, y, z): (u8, u8, u8)| {
        let d = |a: u8, b: u8| (i32::from(a) - i32::from(b)).pow(2);
        d(r, x) + d(g, y) + d(b, z)
    };
    let step = |v: u8| (0..6).min_by_key(|&i| (i32::from(STEPS[i]) - i32::from(v)).abs()).unwrap_or(0);
    let (ri, gi, bi) = (step(r), step(g), step(b));
    let cube = (16 + 36 * ri + 6 * gi + bi, (STEPS[ri], STEPS[gi], STEPS[bi]));
    let grey_index = (0..24u8).min_by_key(|&i| distance((8 + 10 * i, 8 + 10 * i, 8 + 10 * i))).unwrap_or(0);
    let grey =
        (232 + usize::from(grey_index), (8 + 10 * grey_index, 8 + 10 * grey_index, 8 + 10 * grey_index));
    let (index, _) = if distance(grey.1) < distance(cube.1) { grey } else { cube };
    index as u8
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_tokens_are_the_desktops() {
        let css = include_str!("../../../../shared/ui/src/styles/workspace.css");
        let hex = |color: &Color| match color {
            Color::Rgb(r, g, b) => format!("#{r:02x}{g:02x}{b:02x}"),
            other => panic!("not a 24-bit colour: {other:?}"),
        };
        let theme = Theme::truecolor();
        // The grounds are the terminal's (owner 2026-11-16); the desktop's are still the tokens.
        assert_eq!((theme.bg, theme.panel), (Color::Reset, Color::Reset));
        assert_eq!(Theme::indexed().bg, Color::Reset);
        let token = |(r, g, b): (u8, u8, u8)| Color::Rgb(r, g, b);
        // `#333` and `#999` are written short in the stylesheet.
        for (token, color, short) in [
            ("--workspace-bg", &token(TOKENS[0]), None),
            ("--workspace-panel", &token(TOKENS[1]), None),
            ("--workspace-hover", &theme.hover, Some("#333")),
            ("--workspace-text", &theme.text, None),
            ("--workspace-muted", &theme.muted, Some("#999")),
            ("--workspace-border", &theme.border, None),
            ("--workspace-accent", &theme.accent, None),
        ] {
            let value = short.map_or_else(|| hex(color), str::to_owned);
            assert!(
                css.contains(&format!("{token}:{value};")),
                "{token} is no longer {value} on the desktop"
            );
        }
    }

    #[test]
    fn a_256_colour_terminal_gets_the_nearest_palette_entry() {
        assert_eq!(nearest_256((0x1e, 0x1e, 0x1e)), 234);
        assert_eq!(nearest_256((0xda, 0xda, 0xda)), 253);
        assert_eq!(nearest_256((0xa8, 0x8b, 0xfa)), 141);
        assert_eq!(nearest_256((0xdc, 0x26, 0x26)), 160);
        assert_eq!(Theme::detect(Some("truecolor")), Theme::truecolor());
        assert_eq!(Theme::detect(Some("24bit")), Theme::truecolor());
        assert_eq!(Theme::detect(None), Theme::indexed());
        assert_eq!(Theme::detect(Some("")), Theme::indexed());
    }
}
