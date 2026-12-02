//! The ask line: the line a person types a question for LLeMbas on, in place
//! of the shell's own line. The terminal keeps this editor itself, so nothing
//! typed here ever reaches the shell.

/// The most characters a question may have.
pub const MAX_CHARS: usize = 4000;
/// The most earlier questions that are kept.
pub const MAX_HISTORY: usize = 100;
/// What stands between the prefix and the question.
pub const SEPARATOR: &str = " \u{203a} ";
/// What stands for the part of a long question that is scrolled out.
pub const ELLIPSIS: char = '\u{2026}';

/// What a key press means to the editor. The terminal's part maps its own key
/// codes to these.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Key {
    Char(char),
    Backspace,
    Delete,
    Left,
    Right,
    Home,
    End,
    WordLeft,
    WordRight,
    DeleteWordLeft,
    DeleteWordRight,
    DeleteToStart,
    DeleteToEnd,
    /// An earlier question.
    Up,
    /// A later one, and at last what was being typed.
    Down,
    Enter,
    Cancel,
}

/// What a key did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    Unchanged,
    Changed,
    /// Send this question.
    Submit(String),
    /// Leave the ask line; nothing is sent.
    Cancel,
}

#[derive(Debug, Clone, Default)]
pub struct LineEditor {
    chars: Vec<char>,
    cursor: usize,
    /// Earlier questions, the oldest first.
    history: Vec<String>,
    /// Which earlier question is shown, while walking through them.
    at: Option<usize>,
    /// What was being typed before walking through earlier questions.
    stash: Vec<char>,
}

/// A character as it may stand on the line: a line break or a tab is a space,
/// any other control character is nothing.
fn clean_char(c: char) -> Option<char> {
    if c == '\n' || c == '\r' || c == '\t' {
        Some(' ')
    } else if c.is_control() {
        None
    } else {
        Some(c)
    }
}

impl LineEditor {
    pub fn new(history: &[String]) -> Self {
        LineEditor {
            chars: Vec::new(),
            cursor: 0,
            history: history.to_vec(),
            at: None,
            stash: Vec::new(),
        }
    }

    pub fn text(&self) -> String {
        self.chars.iter().collect()
    }

    pub fn chars(&self) -> &[char] {
        &self.chars
    }

    /// Where the cursor is: before the character of this index.
    pub fn cursor(&self) -> usize {
        self.cursor
    }

    pub fn is_empty(&self) -> bool {
        self.chars.is_empty()
    }

    fn word_left(&self) -> usize {
        let mut i = self.cursor;
        while i > 0 && self.chars[i - 1].is_whitespace() {
            i -= 1;
        }
        while i > 0 && !self.chars[i - 1].is_whitespace() {
            i -= 1;
        }
        i
    }

    fn word_right(&self) -> usize {
        let n = self.chars.len();
        let mut i = self.cursor;
        while i < n && self.chars[i].is_whitespace() {
            i += 1;
        }
        while i < n && !self.chars[i].is_whitespace() {
            i += 1;
        }
        i
    }

    fn set_line(&mut self, chars: Vec<char>) {
        self.chars = chars;
        self.cursor = self.chars.len();
    }

    fn insert_char(&mut self, c: char) -> bool {
        if self.chars.len() >= MAX_CHARS {
            return false;
        }
        self.chars.insert(self.cursor, c);
        self.cursor += 1;
        true
    }

    /// Text put on the line at once: a paste, or composed input. Line breaks
    /// become one space each (a pasted question of several lines is still one
    /// question), other control characters are dropped.
    pub fn insert_text(&mut self, text: &str) -> Outcome {
        let mut changed = false;
        let mut last_was_break = false;
        for c in text.chars() {
            let is_break = c == '\n' || c == '\r';
            if is_break && last_was_break {
                continue;
            }
            last_was_break = is_break;
            if let Some(c) = clean_char(c) {
                if self.insert_char(c) {
                    changed = true;
                }
            }
        }
        if changed {
            Outcome::Changed
        } else {
            Outcome::Unchanged
        }
    }

    pub fn key(&mut self, key: Key) -> Outcome {
        let n = self.chars.len();
        match key {
            Key::Char(c) => match clean_char(c) {
                Some(c) => {
                    if self.insert_char(c) {
                        Outcome::Changed
                    } else {
                        Outcome::Unchanged
                    }
                }
                None => Outcome::Unchanged,
            },
            Key::Backspace => {
                if self.cursor == 0 {
                    return Outcome::Unchanged;
                }
                self.cursor -= 1;
                self.chars.remove(self.cursor);
                Outcome::Changed
            }
            Key::Delete => {
                if self.cursor >= n {
                    return Outcome::Unchanged;
                }
                self.chars.remove(self.cursor);
                Outcome::Changed
            }
            Key::Left => {
                if self.cursor == 0 {
                    return Outcome::Unchanged;
                }
                self.cursor -= 1;
                Outcome::Changed
            }
            Key::Right => {
                if self.cursor >= n {
                    return Outcome::Unchanged;
                }
                self.cursor += 1;
                Outcome::Changed
            }
            Key::Home => {
                if self.cursor == 0 {
                    return Outcome::Unchanged;
                }
                self.cursor = 0;
                Outcome::Changed
            }
            Key::End => {
                if self.cursor == n {
                    return Outcome::Unchanged;
                }
                self.cursor = n;
                Outcome::Changed
            }
            Key::WordLeft => {
                let to = self.word_left();
                if to == self.cursor {
                    return Outcome::Unchanged;
                }
                self.cursor = to;
                Outcome::Changed
            }
            Key::WordRight => {
                let to = self.word_right();
                if to == self.cursor {
                    return Outcome::Unchanged;
                }
                self.cursor = to;
                Outcome::Changed
            }
            Key::DeleteWordLeft => {
                let to = self.word_left();
                if to == self.cursor {
                    return Outcome::Unchanged;
                }
                self.chars.drain(to..self.cursor);
                self.cursor = to;
                Outcome::Changed
            }
            Key::DeleteWordRight => {
                let to = self.word_right();
                if to == self.cursor {
                    return Outcome::Unchanged;
                }
                self.chars.drain(self.cursor..to);
                Outcome::Changed
            }
            Key::DeleteToStart => {
                if self.cursor == 0 {
                    return Outcome::Unchanged;
                }
                self.chars.drain(0..self.cursor);
                self.cursor = 0;
                Outcome::Changed
            }
            Key::DeleteToEnd => {
                if self.cursor >= n {
                    return Outcome::Unchanged;
                }
                self.chars.truncate(self.cursor);
                Outcome::Changed
            }
            Key::Up => {
                if self.history.is_empty() {
                    return Outcome::Unchanged;
                }
                let next = match self.at {
                    None => {
                        self.stash = self.chars.clone();
                        self.history.len() - 1
                    }
                    Some(0) => return Outcome::Unchanged,
                    Some(i) => i - 1,
                };
                self.at = Some(next);
                let line: Vec<char> = self.history[next].chars().collect();
                self.set_line(line);
                Outcome::Changed
            }
            Key::Down => {
                let i = match self.at {
                    None => return Outcome::Unchanged,
                    Some(i) => i,
                };
                if i + 1 < self.history.len() {
                    self.at = Some(i + 1);
                    let line: Vec<char> = self.history[i + 1].chars().collect();
                    self.set_line(line);
                } else {
                    self.at = None;
                    let line = std::mem::take(&mut self.stash);
                    self.set_line(line);
                }
                Outcome::Changed
            }
            Key::Enter => {
                let text = self.text();
                let text = text.trim();
                if text.is_empty() {
                    Outcome::Cancel
                } else {
                    Outcome::Submit(text.to_string())
                }
            }
            Key::Cancel => Outcome::Cancel,
        }
    }
}

/// Keep a question that was sent among the earlier ones: the newest last, each
/// once, no more than [`MAX_HISTORY`].
pub fn remember(history: &mut Vec<String>, line: &str) {
    let line = line.trim();
    if line.is_empty() {
        return;
    }
    history.retain(|h| h != line);
    history.push(line.to_string());
    if history.len() > MAX_HISTORY {
        let extra = history.len() - MAX_HISTORY;
        history.drain(0..extra);
    }
}

/// The ask line as it fits one row of a pane.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct View {
    /// What stands before the question: the prefix and the separator, or less
    /// when the row is narrow.
    pub lead: String,
    /// The part of the question that shows.
    pub text: String,
    /// The column of the cursor in the row.
    pub cursor_col: usize,
}

/// Fit the ask line into `cols` columns. `width` gives the columns a character
/// takes. The cursor is always in the row; a question longer than the row
/// scrolls, with an ellipsis where its beginning went.
pub fn view(
    prefix: &str,
    chars: &[char],
    cursor: usize,
    cols: usize,
    width: &dyn Fn(char) -> usize,
) -> View {
    let cursor = cursor.min(chars.len());
    let text_width = |s: &str| -> usize { s.chars().map(|c| width(c)).sum() };

    let full = format!("{}{}", prefix, SEPARATOR);
    let short = format!("{} ", SEPARATOR.trim());
    let lead = if text_width(&full) + 8 <= cols {
        full
    } else if text_width(&short) + 2 <= cols {
        short
    } else {
        String::new()
    };
    let lead_width = text_width(&lead);
    // the columns the question has, and one of them is kept for the cursor
    let limit = cols.saturating_sub(lead_width);
    let room = limit.saturating_sub(1);

    let before: usize = chars[..cursor].iter().map(|c| width(*c)).sum();
    let mut first = 0;
    if before > room {
        // scrolled: one column goes to the ellipsis
        let budget = room.saturating_sub(1);
        first = cursor;
        let mut acc = 0;
        while first > 0 {
            let w = width(chars[first - 1]);
            if acc + w > budget {
                break;
            }
            acc += w;
            first -= 1;
        }
    }

    let mut text = String::new();
    let mut used = 0;
    if first > 0 && limit > 0 {
        text.push(ELLIPSIS);
        used += 1;
    }
    let mut cursor_col = lead_width + used;
    for (i, c) in chars.iter().enumerate().skip(first) {
        let w = width(*c);
        if used + w > limit {
            break;
        }
        text.push(*c);
        used += w;
        if i < cursor {
            cursor_col = lead_width + used;
        }
    }
    cursor_col = cursor_col.min(cols.saturating_sub(1));
    View {
        lead,
        text,
        cursor_col,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn typed(editor: &mut LineEditor, text: &str) {
        for c in text.chars() {
            editor.key(Key::Char(c));
        }
    }

    fn one(_: char) -> usize {
        1
    }

    #[test]
    fn typing_and_moving() {
        let mut e = LineEditor::new(&[]);
        assert!(e.is_empty());
        typed(&mut e, "why did it fail");
        assert_eq!(e.text(), "why did it fail");
        assert_eq!(e.cursor(), 15);
        assert_eq!(e.key(Key::Home), Outcome::Changed);
        assert_eq!(e.cursor(), 0);
        assert_eq!(e.key(Key::Home), Outcome::Unchanged);
        assert_eq!(e.key(Key::Left), Outcome::Unchanged);
        assert_eq!(e.key(Key::Backspace), Outcome::Unchanged);
        e.key(Key::WordRight);
        assert_eq!(e.cursor(), 3);
        e.key(Key::WordRight);
        assert_eq!(e.cursor(), 7);
        e.key(Key::WordLeft);
        assert_eq!(e.cursor(), 4);
        e.key(Key::End);
        assert_eq!(e.cursor(), 15);
        assert_eq!(e.key(Key::End), Outcome::Unchanged);
        assert_eq!(e.key(Key::Right), Outcome::Unchanged);
        assert_eq!(e.key(Key::Delete), Outcome::Unchanged);
        e.key(Key::Left);
        e.key(Key::Char('!'));
        assert_eq!(e.text(), "why did it fai!l");
    }

    #[test]
    fn deleting() {
        let mut e = LineEditor::new(&[]);
        typed(&mut e, "one two  three");
        assert_eq!(e.key(Key::DeleteWordLeft), Outcome::Changed);
        assert_eq!(e.text(), "one two  ");
        e.key(Key::DeleteWordLeft);
        assert_eq!(e.text(), "one ");
        e.key(Key::Backspace);
        assert_eq!(e.text(), "one");
        e.key(Key::Home);
        e.key(Key::Delete);
        assert_eq!(e.text(), "ne");
        typed(&mut e, "x y ");
        assert_eq!(e.text(), "x y ne");
        e.key(Key::DeleteToEnd);
        assert_eq!(e.text(), "x y ");
        assert_eq!(e.key(Key::DeleteToEnd), Outcome::Unchanged);
        e.key(Key::Home);
        e.key(Key::DeleteWordRight);
        assert_eq!(e.text(), " y ");
        e.key(Key::End);
        e.key(Key::DeleteToStart);
        assert_eq!(e.text(), "");
        assert_eq!(e.key(Key::DeleteToStart), Outcome::Unchanged);
        assert_eq!(e.key(Key::DeleteWordLeft), Outcome::Unchanged);
        assert_eq!(e.key(Key::DeleteWordRight), Outcome::Unchanged);
    }

    #[test]
    fn sending_and_leaving() {
        let mut e = LineEditor::new(&[]);
        assert_eq!(
            e.key(Key::Enter),
            Outcome::Cancel,
            "an empty line sends nothing"
        );
        typed(&mut e, "   ");
        assert_eq!(e.key(Key::Enter), Outcome::Cancel, "nor a blank one");
        typed(&mut e, "hello ");
        assert_eq!(e.key(Key::Enter), Outcome::Submit("hello".to_string()));
        assert_eq!(e.key(Key::Cancel), Outcome::Cancel);
    }

    #[test]
    fn control_characters_never_stand_on_the_line() {
        let mut e = LineEditor::new(&[]);
        assert_eq!(e.key(Key::Char('\u{1b}')), Outcome::Unchanged);
        assert_eq!(e.key(Key::Char('\u{7}')), Outcome::Unchanged);
        assert_eq!(e.key(Key::Char('\u{9b}')), Outcome::Unchanged);
        assert_eq!(e.key(Key::Char('\t')), Outcome::Changed);
        assert_eq!(e.text(), " ");
        let mut e = LineEditor::new(&[]);
        assert_eq!(
            e.insert_text("first\r\nsecond\n\nthird\u{1b}[31m\u{7}"),
            Outcome::Changed
        );
        assert_eq!(e.text(), "first second third[31m");
        assert_eq!(e.insert_text("\u{1b}\u{7}"), Outcome::Unchanged);
    }

    #[test]
    fn pasting_goes_in_at_the_cursor() {
        let mut e = LineEditor::new(&[]);
        typed(&mut e, "ab");
        e.key(Key::Left);
        e.insert_text("XY");
        assert_eq!(e.text(), "aXYb");
        assert_eq!(e.cursor(), 3);
    }

    #[test]
    fn a_question_is_not_endless() {
        let mut e = LineEditor::new(&[]);
        let long: String = std::iter::repeat('a').take(MAX_CHARS + 50).collect();
        e.insert_text(&long);
        assert_eq!(e.chars().len(), MAX_CHARS);
        assert_eq!(e.key(Key::Char('b')), Outcome::Unchanged);
    }

    #[test]
    fn earlier_questions() {
        let history = vec!["first".to_string(), "second".to_string()];
        let mut e = LineEditor::new(&history);
        typed(&mut e, "dra");
        assert_eq!(e.key(Key::Up), Outcome::Changed);
        assert_eq!(e.text(), "second");
        assert_eq!(e.cursor(), 6);
        e.key(Key::Up);
        assert_eq!(e.text(), "first");
        assert_eq!(e.key(Key::Up), Outcome::Unchanged);
        e.key(Key::Down);
        assert_eq!(e.text(), "second");
        e.key(Key::Down);
        assert_eq!(e.text(), "dra", "back to what was being typed");
        assert_eq!(e.key(Key::Down), Outcome::Unchanged);
        let mut none = LineEditor::new(&[]);
        assert_eq!(none.key(Key::Up), Outcome::Unchanged);
    }

    #[test]
    fn remembering() {
        let mut h = Vec::new();
        remember(&mut h, "  one ");
        remember(&mut h, "two");
        remember(&mut h, "one");
        remember(&mut h, "   ");
        assert_eq!(h, vec!["two".to_string(), "one".to_string()]);
        for i in 0..(MAX_HISTORY + 10) {
            remember(&mut h, &format!("q{}", i));
        }
        assert_eq!(h.len(), MAX_HISTORY);
        assert_eq!(h[h.len() - 1], format!("q{}", MAX_HISTORY + 9));
    }

    #[test]
    fn the_line_fits_the_row() {
        let chars: Vec<char> = "hello".chars().collect();
        let v = view("llembas m \u{b7} auto", &chars, 5, 80, &one);
        assert_eq!(v.lead, "llembas m \u{b7} auto \u{203a} ");
        assert_eq!(v.text, "hello");
        assert_eq!(v.cursor_col, 19 + 5);
        let v = view("llembas", &chars, 2, 80, &one);
        assert_eq!(v.cursor_col, 10 + 2);
    }

    #[test]
    fn a_long_question_scrolls() {
        let chars: Vec<char> = "abcdefghijklmnopqrstuvwxyz".chars().collect();
        // lead "p › " is 4 columns, the row has 14: ten for the question
        let v = view("p", &chars, 26, 14, &one);
        assert_eq!(v.lead, "p \u{203a} ");
        assert_eq!(v.text, "\u{2026}stuvwxyz");
        assert_eq!(v.cursor_col, 13, "the cursor stays in the row");
        let v = view("p", &chars, 0, 14, &one);
        assert_eq!(v.text, "abcdefghij");
        assert_eq!(v.cursor_col, 4);
        let v = view("p", &chars, 9, 14, &one);
        assert_eq!(v.text, "abcdefghij", "not scrolled while the cursor fits");
        assert_eq!(v.cursor_col, 13);
        let v = view("p", &chars, 10, 14, &one);
        assert_eq!(v.text, "\u{2026}cdefghijk");
        assert_eq!(v.cursor_col, 13);
    }

    #[test]
    fn a_narrow_row_gives_up_the_prefix() {
        let chars: Vec<char> = "hi".chars().collect();
        let v = view("llembas big-model \u{b7} manual", &chars, 2, 20, &one);
        assert_eq!(v.lead, "\u{203a} ");
        assert_eq!(v.text, "hi");
        assert_eq!(v.cursor_col, 4);
        let v = view("llembas", &chars, 2, 3, &one);
        assert_eq!(v.lead, "");
        assert_eq!(v.cursor_col, 2);
        let v = view("llembas", &chars, 2, 0, &one);
        assert_eq!(v.text, "");
        assert_eq!(v.cursor_col, 0);
    }

    #[test]
    fn wide_characters_take_two_columns() {
        let wide = |c: char| if c == '\u{4e2d}' { 2 } else { 1 };
        let chars: Vec<char> = "a\u{4e2d}b".chars().collect();
        let v = view("p", &chars, 2, 40, &wide);
        assert_eq!(v.cursor_col, 4 + 3);
        // six columns for the question: a wide character that does not fit is left out
        let chars: Vec<char> = "\u{4e2d}\u{4e2d}\u{4e2d}\u{4e2d}".chars().collect();
        let v = view("p", &chars, 0, 9, &wide);
        assert_eq!(v.lead, "\u{203a} ");
        assert_eq!(v.text, "\u{4e2d}\u{4e2d}\u{4e2d}");
    }
}
