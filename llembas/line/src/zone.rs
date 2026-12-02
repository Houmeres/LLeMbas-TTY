//! The shell's input line, read from the screen.
//!
//! The terminal does not follow what is typed: a shell edits its line in ways
//! key presses do not show (history, completion, a widget). What the line
//! holds is read back from the cells the shell drew. A shell with the shell
//! integration marks them: cells written after the end of its prompt (OSC 133
//! B) are *input* until the command starts.
//!
//! The terminal's part turns the rows near the cursor into [`Cell`]s; this
//! module finds the input line among them.

/// One cell of a row as the terminal has it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Cell {
    /// Its first column.
    pub col: usize,
    /// The columns it takes (1, or 2 for a wide character).
    pub width: usize,
    /// What it shows.
    pub text: String,
    /// Marked as input by the shell integration.
    pub input: bool,
}

/// The cells of a row that hold something, by column.
pub type Row = Vec<Cell>;

/// Where a part of the input line's text is on the screen.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Piece {
    /// Index of its row among the rows given.
    pub row: usize,
    pub col: usize,
    pub width: usize,
    /// Its bytes in [`Zone::text`].
    pub start: usize,
    pub end: usize,
}

/// The input line.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Zone {
    /// Everything on the line.
    pub text: String,
    /// The byte in `text` the cursor stands before.
    pub cursor: usize,
    /// Where each cell's text is.
    pub pieces: Vec<Piece>,
}

impl Zone {
    /// What is typed up to the cursor.
    pub fn typed(&self) -> &str {
        &self.text[..self.cursor]
    }

    /// What the line holds after the cursor.
    pub fn after(&self) -> &str {
        &self.text[self.cursor..]
    }

    /// Is the cursor at the end of what is typed? (Cells a shell blanked when
    /// something was deleted do not count.)
    pub fn at_end(&self) -> bool {
        self.after().trim().is_empty()
    }
}

/// The run of input cells of a row that touches column `at`: the indices
/// `[from, to)` into the row. A cell touches when it ends at `at` (the cursor
/// is right after it) or starts at it.
fn run_touching(row: &[Cell], at: usize) -> Option<(usize, usize)> {
    let mut k = None;
    for (i, cell) in row.iter().enumerate() {
        if !cell.input {
            continue;
        }
        let end = cell.col + cell.width.max(1);
        if at > 0 && cell.col < at && at <= end {
            // the cell just before the cursor wins over the one under it
            k = Some(i);
            break;
        }
        if cell.col == at && k.is_none() {
            k = Some(i);
        }
    }
    let k = k?;
    Some(extend_run(row, k))
}

/// Grow a run from the cell of index `k` to every input cell that follows on
/// without a gap, both ways.
fn extend_run(row: &[Cell], k: usize) -> (usize, usize) {
    let mut from = k;
    while from > 0 {
        let prev = &row[from - 1];
        if prev.input && prev.col + prev.width.max(1) == row[from].col {
            from -= 1;
        } else {
            break;
        }
    }
    let mut to = k + 1;
    while to < row.len() {
        let prev = &row[to - 1];
        if row[to].input && prev.col + prev.width.max(1) == row[to].col {
            to += 1;
        } else {
            break;
        }
    }
    (from, to)
}

/// Does a row hold input that shows something? (An input cell that is blank
/// does not count: a line that was typed and wiped is empty.)
pub fn row_has_input(row: &Row) -> bool {
    row.iter()
        .any(|cell| cell.input && !cell.text.trim().is_empty())
}

/// Find the input line the cursor is on.
///
/// - `rows`: some rows of the screen, top to bottom, among them the cursor's;
/// - `cursor_row`: the index of the cursor's row in `rows`, `cursor_col` its column;
/// - `cols`: the width of the pane (a line that reaches it carries on in the next row);
/// - `max_rows`: a line of more rows than this is not taken.
///
/// `None` when the cursor is not on an input line: no shell integration, a
/// program other than the shell has the pane, or the line is too long.
pub fn input_zone(
    rows: &[Row],
    cursor_row: usize,
    cursor_col: usize,
    cols: usize,
    max_rows: usize,
) -> Option<Zone> {
    let row = rows.get(cursor_row)?;
    let (from, to) = run_touching(row, cursor_col)?;

    // (row index, from, to), top to bottom
    let mut runs: Vec<(usize, usize, usize)> = vec![(cursor_row, from, to)];

    // A run that starts in the first column carries on from the row above,
    // when that row's input reaches the last column.
    let mut r = cursor_row;
    let mut first_from = from;
    while r > 0 && rows[r][first_from].col == 0 {
        let above = &rows[r - 1];
        let last = match above.last() {
            Some(last) => last,
            None => break,
        };
        if !last.input || last.col + last.width.max(1) < cols {
            break;
        }
        let (f, t) = extend_run(above, above.len() - 1);
        runs.insert(0, (r - 1, f, t));
        if runs.len() > max_rows {
            return None;
        }
        r -= 1;
        first_from = f;
    }

    // And one that reaches the last column carries on in the row below.
    let mut r = cursor_row;
    let mut last_to = to;
    while r + 1 < rows.len() {
        let last = &rows[r][last_to - 1];
        if last.col + last.width.max(1) < cols {
            break;
        }
        let below = &rows[r + 1];
        match below.first() {
            Some(first) if first.input && first.col == 0 => {}
            _ => break,
        }
        let (f, t) = extend_run(below, 0);
        runs.push((r + 1, f, t));
        if runs.len() > max_rows {
            return None;
        }
        r += 1;
        last_to = t;
    }

    let mut text = String::new();
    let mut pieces = Vec::new();
    let mut cursor = None;
    for (r, f, t) in runs {
        for cell in &rows[r][f..t] {
            if cursor.is_none() && (r > cursor_row || (r == cursor_row && cell.col >= cursor_col)) {
                cursor = Some(text.len());
            }
            let start = text.len();
            text.push_str(&cell.text);
            pieces.push(Piece {
                row: r,
                col: cell.col,
                width: cell.width.max(1),
                start,
                end: text.len(),
            });
        }
    }
    let cursor = cursor.unwrap_or(text.len());
    Some(Zone {
        text,
        cursor,
        pieces,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A row from a picture of it: `p` marks a prompt cell, `i` an input cell,
    /// `.` a cell nothing was written to. `text` gives the characters.
    fn row(text: &str, marks: &str) -> Row {
        let mut cells = Vec::new();
        for (col, (c, m)) in text.chars().zip(marks.chars()).enumerate() {
            if m == '.' {
                continue;
            }
            cells.push(Cell {
                col,
                width: 1,
                text: c.to_string(),
                input: m == 'i',
            });
        }
        cells
    }

    #[test]
    fn whether_a_row_holds_input() {
        assert!(row_has_input(&row("$ git st", "ppiiiiii")));
        assert!(!row_has_input(&row("$ ", "pp")), "an empty prompt");
        assert!(
            !row_has_input(&row("$    ", "ppiii")),
            "typed and wiped: blank input cells are no input"
        );
        assert!(!row_has_input(&Vec::new()));
    }

    #[test]
    fn the_line_after_the_prompt() {
        let rows = vec![row("$ git st", "ppiiiiii")];
        let z = input_zone(&rows, 0, 8, 80, 3).unwrap();
        assert_eq!(z.text, "git st");
        assert_eq!(z.typed(), "git st");
        assert_eq!(z.after(), "");
        assert!(z.at_end());
        assert_eq!(z.pieces.len(), 6);
        assert_eq!(z.pieces[0].col, 2);
        assert_eq!((z.pieces[5].start, z.pieces[5].end), (5, 6));
    }

    #[test]
    fn the_cursor_inside_the_line() {
        let rows = vec![row("$ git st", "ppiiiiii")];
        let z = input_zone(&rows, 0, 5, 80, 3).unwrap();
        assert_eq!(z.typed(), "git");
        assert_eq!(z.after(), " st");
        assert!(!z.at_end());
        let z = input_zone(&rows, 0, 2, 80, 3).unwrap();
        assert_eq!(z.typed(), "", "at the start of the line");
        assert_eq!(z.after(), "git st");
    }

    #[test]
    fn cells_blanked_by_a_deletion_are_not_typed() {
        // "git status" typed, then the last four characters deleted
        let rows = vec![row("$ git st    ", "ppiiiiiiiiii")];
        let z = input_zone(&rows, 0, 8, 80, 3).unwrap();
        assert_eq!(z.typed(), "git st");
        assert!(z.at_end());
    }

    #[test]
    fn a_typed_space_at_the_end_is_typed() {
        let rows = vec![row("$ git ", "ppiiii")];
        let z = input_zone(&rows, 0, 6, 80, 3).unwrap();
        assert_eq!(z.typed(), "git ");
    }

    #[test]
    fn no_input_cells_no_line() {
        // a fresh prompt, a program's own prompt, a shell without the integration
        assert_eq!(input_zone(&[row("$ ", "pp")], 0, 2, 80, 3), None);
        assert_eq!(
            input_zone(&[row(">>> x = 1", "ppppppppp")], 0, 9, 80, 3),
            None
        );
        assert_eq!(input_zone(&[row("", "")], 0, 0, 80, 3), None);
        assert_eq!(input_zone(&[], 0, 0, 80, 3), None);
        assert_eq!(input_zone(&[row("$ ls", "ppii")], 3, 4, 80, 3), None);
    }

    #[test]
    fn the_command_above_is_another_line() {
        // `cd x` ran and printed nothing; a new prompt, "ls" typed
        let rows = vec![row("$ cd x", "ppiiii"), row("$ ls", "ppii")];
        let z = input_zone(&rows, 1, 4, 80, 3).unwrap();
        assert_eq!(z.text, "ls");
        // and the cursor on a row below a command that ran is on no line
        let rows = vec![row("$ cd x", "ppiiii"), row("", "")];
        assert_eq!(input_zone(&rows, 1, 0, 80, 3), None);
    }

    #[test]
    fn something_drawn_further_right_is_not_the_line() {
        // a prompt part at the right edge, drawn by the shell after the line's start
        let rows = vec![row("$ ls        12:00", "ppii........iiiii")];
        let z = input_zone(&rows, 0, 4, 80, 3).unwrap();
        assert_eq!(z.text, "ls");
        assert!(z.at_end());
        // the cursor two columns past the end is not on the line
        assert_eq!(input_zone(&rows, 0, 6, 80, 3), None);
    }

    #[test]
    fn a_line_that_wraps() {
        let rows = vec![
            row("$ abcdef", "ppiiiiii"),
            row("ghijklmn", "iiiiiiii"),
            row("op", "ii"),
        ];
        let z = input_zone(&rows, 2, 2, 8, 3).unwrap();
        assert_eq!(z.text, "abcdefghijklmnop");
        assert!(z.at_end());
        assert_eq!(z.pieces[6].row, 1);
        assert_eq!(z.pieces[6].col, 0);
        // the cursor in the first row: the rows below belong to the line
        let z = input_zone(&rows, 0, 4, 8, 3).unwrap();
        assert_eq!(z.typed(), "ab");
        assert_eq!(z.after(), "cdefghijklmnop");
        // too many rows: not taken
        assert_eq!(input_zone(&rows, 2, 2, 8, 2), None);
        assert_eq!(input_zone(&rows, 0, 4, 8, 2), None);
    }

    #[test]
    fn a_row_above_that_does_not_reach_the_edge_is_not_joined() {
        let rows = vec![row("$ abc", "ppiii"), row("def", "iii")];
        let z = input_zone(&rows, 1, 3, 8, 3).unwrap();
        assert_eq!(z.text, "def");
    }

    #[test]
    fn wide_characters() {
        let rows = vec![vec![
            Cell {
                col: 0,
                width: 1,
                text: "$".to_string(),
                input: false,
            },
            Cell {
                col: 1,
                width: 2,
                text: "\u{4e2d}".to_string(),
                input: true,
            },
            Cell {
                col: 3,
                width: 1,
                text: "a".to_string(),
                input: true,
            },
        ]];
        let z = input_zone(&rows, 0, 4, 80, 3).unwrap();
        assert_eq!(z.text, "\u{4e2d}a");
        assert_eq!(
            (z.pieces[0].start, z.pieces[0].end, z.pieces[0].width),
            (0, 3, 2)
        );
        let z = input_zone(&rows, 0, 3, 80, 3).unwrap();
        assert_eq!(z.typed(), "\u{4e2d}");
    }
}
