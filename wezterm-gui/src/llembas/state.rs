//! LLeMbas TTY: what the layer said is on, and what outlives one pane.

use parking_lot::Mutex;
use termwiz::color::ColorAttribute;

/// A colour of the layer's options: `None` leaves a cell as it was.
pub type Color = Option<ColorAttribute>;

/// The colours the terminal's own drawing uses. They come from the layer's
/// options (`colors`), where each is a number of the colour scheme's palette
/// by default, so that every one follows the theme.
#[derive(Debug, Clone, PartialEq)]
pub struct Colors {
    pub prefix: Color,
    pub ghost: Color,
    pub notice: Color,
    pub command: Color,
    pub unknown: Color,
    pub option: Color,
    pub string: Color,
    pub variable: Color,
    pub operator: Color,
    pub comment: Color,
    pub path: Color,
}

impl Default for Colors {
    fn default() -> Self {
        // the same as M.COLORS in llembas/lua/llembas/core.lua
        let palette = |n: u8| Some(ColorAttribute::PaletteIndex(n));
        Colors {
            prefix: palette(6),
            ghost: palette(8),
            notice: palette(3),
            command: palette(2),
            unknown: palette(1),
            option: None,
            string: palette(3),
            variable: palette(6),
            operator: palette(5),
            comment: palette(8),
            path: palette(4),
        }
    }
}

/// What the layer said is on. Until it says anything, nothing is: a terminal
/// started without the layer draws nothing of ours.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Options {
    pub suggestions: bool,
    pub highlight: bool,
    pub ai_complete: bool,
    /// The path of the LLeMbas CLI; empty when there is none.
    pub cli: String,
    pub history: bool,
    pub history_max: usize,
    pub colors: Colors,
}

lazy_static::lazy_static! {
    static ref OPTIONS: Mutex<Options> = Mutex::new(Options::default());
    /// Earlier questions of the ask line, for this run of the terminal only.
    static ref QUESTIONS: Mutex<Vec<String>> = Mutex::new(Vec::new());
}

pub fn options() -> Options {
    OPTIONS.lock().clone()
}

pub fn set_options(options: Options) {
    *OPTIONS.lock() = options;
}

pub fn questions() -> Vec<String> {
    QUESTIONS.lock().clone()
}

pub fn remember_question(line: &str) {
    llembas_line::editor::remember(&mut QUESTIONS.lock(), line);
}
