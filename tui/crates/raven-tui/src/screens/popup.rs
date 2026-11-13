//! The popup's place in the screen registry: it has the keyboard while one is open (the quick
//! switcher, the spotlight, a menu, the key overlay). The shell draws it over the panes
//! (`shell::overlay`), so there is nothing to draw here.

use ratatui::Frame;
use ratatui::layout::Rect;

use super::{POPUP, ScreenSpec, no_mouse};
use crate::app::App;
use crate::keymap::Context;
use crate::shell::overlay;

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: POPUP, context: Some(Context::Popup), render, mouse: no_mouse, text: overlay::text };

fn render(_: &mut App, _: &mut Frame, _: Rect) {}
