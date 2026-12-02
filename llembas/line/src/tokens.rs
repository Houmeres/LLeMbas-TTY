//! The parts of a shell command line, for its colours.
//!
//! This is not a shell's parser. It reads one line the way a person reads it:
//! the command, its options, strings, variables, the signs between commands,
//! a comment. It is the same for bash, zsh and their relatives, and a line it
//! does not understand is simply left less coloured. Nothing is expanded and
//! nothing is run.
//!
//! All positions are bytes of the line. Every sign this looks for is ASCII, so
//! a position is never inside a character.

/// What a part of the line is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    /// The plain text of a word that stands where a command stands.
    Command,
    /// The plain text of any other word.
    Word,
    /// A word that begins with `-`.
    Option,
    /// A quoted string.
    String,
    /// `$name`, `${…}`, and the name of an assignment.
    Variable,
    /// A sign between commands, or a redirection.
    Operator,
    /// `#` to the end of the line.
    Comment,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Token {
    pub start: usize,
    pub end: usize,
    pub kind: Kind,
}

/// What a whole word is to the command line.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Role {
    Command,
    Argument,
    Option,
    /// `NAME=value` before a command.
    Assignment,
    /// The file of a redirection.
    Target,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Word {
    pub start: usize,
    pub end: usize,
    pub role: Role,
    /// What the word says with its quotes taken off, for a command, an
    /// argument or a target; `None` when that cannot be known without the
    /// shell (a variable, a pattern).
    pub value: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Parsed {
    /// The coloured parts, in order, never overlapping.
    pub tokens: Vec<Token>,
    pub words: Vec<Word>,
}

/// Words after which another command stands.
const BEFORE_A_COMMAND: &[&str] = &[
    "!", "builtin", "command", "do", "doas", "elif", "else", "exec", "if", "nohup", "sudo", "then",
    "time", "until", "while",
];

/// What every shell of the family knows without looking in `PATH`: its own
/// words and its built-in commands.
const BUILTINS: &[&str] = &[
    "!", ".", ":", "[", "[[", "alias", "bg", "bind", "break", "builtin", "case", "cd", "command",
    "continue", "declare", "dirs", "disown", "do", "done", "echo", "elif", "else", "esac", "eval",
    "exec", "exit", "export", "false", "fc", "fg", "fi", "for", "function", "getopts", "hash",
    "help", "history", "if", "in", "jobs", "kill", "let", "local", "logout", "popd", "printf",
    "pushd", "pwd", "read", "readonly", "return", "select", "set", "shift", "shopt", "source",
    "suspend", "test", "then", "time", "times", "trap", "true", "type", "typeset", "ulimit",
    "umask", "unalias", "unset", "until", "wait", "while",
];

pub fn is_builtin(name: &str) -> bool {
    BUILTINS.contains(&name)
}

fn is_name_start(c: u8) -> bool {
    c.is_ascii_alphabetic() || c == b'_'
}

fn is_name_char(c: u8) -> bool {
    c.is_ascii_alphanumeric() || c == b'_'
}

/// From an opening `'` at `j` to after its closing one (or the end).
fn skip_single(b: &[u8], j: usize) -> usize {
    let mut k = j + 1;
    while k < b.len() {
        if b[k] == b'\'' {
            return k + 1;
        }
        k += 1;
    }
    b.len()
}

/// From an opening quote at `j` to after its closing one (or the end), where a
/// backslash takes the character after it: `"…"` and `$'…'`.
fn skip_escaped(b: &[u8], j: usize, quote: u8) -> usize {
    let mut k = j + 1;
    while k < b.len() {
        if b[k] == b'\\' {
            k += 2;
            continue;
        }
        if b[k] == quote {
            return k + 1;
        }
        k += 1;
    }
    b.len()
}

/// The length of the variable that starts with the `$` at `k`; 1 when the `$`
/// is only a `$`.
fn variable_len(b: &[u8], k: usize) -> usize {
    let n = b.len();
    if k + 1 >= n {
        return 1;
    }
    let c = b[k + 1];
    if c == b'{' {
        let mut m = k + 2;
        while m < n {
            if b[m] == b'}' {
                return m + 1 - k;
            }
            m += 1;
        }
        return n - k;
    }
    if is_name_start(c) {
        let mut m = k + 2;
        while m < n && is_name_char(b[m]) {
            m += 1;
        }
        return m - k;
    }
    if c.is_ascii_digit() || b"?!#$*@-".contains(&c) {
        return 2;
    }
    1
}

/// The length of the sign that starts at `i`, when one does.
fn operator_len(b: &[u8], i: usize) -> Option<usize> {
    let n = b.len();
    let at = |k: usize| -> u8 {
        if k < n {
            b[k]
        } else {
            0
        }
    };
    let c = b[i];
    match c {
        b';' => Some(if at(i + 1) == b';' { 2 } else { 1 }),
        b'|' => Some(if at(i + 1) == b'|' || at(i + 1) == b'&' {
            2
        } else {
            1
        }),
        b'&' => {
            if at(i + 1) == b'&' {
                Some(2)
            } else if at(i + 1) == b'>' {
                Some(if at(i + 2) == b'>' { 3 } else { 2 })
            } else {
                Some(1)
            }
        }
        b'(' | b')' | b'`' => Some(1),
        b'$' if at(i + 1) == b'(' => Some(2),
        b'<' | b'>' => Some(redirect_len(b, i)),
        _ if c.is_ascii_digit() => {
            // a file descriptor before a redirection: 2> 2>&1
            let mut k = i;
            while k < n && b[k].is_ascii_digit() {
                k += 1;
            }
            if at(k) == b'<' || at(k) == b'>' {
                Some(k - i + redirect_len(b, k))
            } else {
                None
            }
        }
        _ => None,
    }
}

/// The length of the redirection whose `<` or `>` is at `i`.
fn redirect_len(b: &[u8], i: usize) -> usize {
    let n = b.len();
    let mut k = i + 1;
    if k < n && b[k] == b[i] {
        // << >>
        k += 1;
        if k < n && b[i] == b'<' && b[k] == b'<' {
            // <<<
            k += 1;
        }
        return k - i;
    }
    if k < n && b[k] == b'|' && b[i] == b'>' {
        return 2;
    }
    if k < n && b[k] == b'&' {
        // >&  >&2  <&-
        k += 1;
        if k < n && b[k] == b'-' {
            k += 1;
        } else {
            while k < n && b[k].is_ascii_digit() {
                k += 1;
            }
        }
    }
    k - i
}

/// Does this redirection name its own target (`2>&1`, `<&-`)?
fn redirect_is_whole(op: &str) -> bool {
    match op.find('&') {
        Some(amp) => amp + 1 < op.len() && !op.starts_with('&'),
        None => false,
    }
}

/// Where the word that starts at `i` ends.
fn word_end(b: &[u8], i: usize) -> usize {
    let n = b.len();
    let mut j = i;
    while j < n {
        match b[j] {
            b' ' | b'\t' | b';' | b'|' | b'&' | b'(' | b')' | b'<' | b'>' | b'`' => break,
            b'\\' => j += 2,
            b'\'' => j = skip_single(b, j),
            b'"' => j = skip_escaped(b, j, b'"'),
            b'$' if j + 1 < n && b[j + 1] == b'\'' => j = skip_escaped(b, j + 1, b'\''),
            b'$' if j + 1 < n && b[j + 1] == b'(' => break,
            b'$' => j += variable_len(b, j),
            _ => j += 1,
        }
    }
    j.min(n)
}

/// The length of `NAME=` or `NAME+=` at the start of a word, when the word is
/// an assignment.
fn assignment_len(raw: &str) -> Option<usize> {
    let b = raw.as_bytes();
    if b.is_empty() || !is_name_start(b[0]) {
        return None;
    }
    let mut k = 1;
    while k < b.len() && is_name_char(b[k]) {
        k += 1;
    }
    if k < b.len() && b[k] == b'+' {
        k += 1;
    }
    if k < b.len() && b[k] == b'=' {
        Some(k + 1)
    } else {
        None
    }
}

/// What a word says with its quotes taken off; `None` when it holds something
/// only the shell can resolve (a variable, a substitution, a pattern).
pub fn plain_value(raw: &str) -> Option<String> {
    let mut out = String::new();
    let mut chars = raw.chars();
    while let Some(c) = chars.next() {
        match c {
            '$' | '`' | '*' | '?' | '[' | '{' => return None,
            '\\' => match chars.next() {
                Some(next) => out.push(next),
                None => out.push('\\'),
            },
            '\'' => {
                for q in chars.by_ref() {
                    if q == '\'' {
                        break;
                    }
                    out.push(q);
                }
            }
            '"' => {
                while let Some(q) = chars.next() {
                    match q {
                        '"' => break,
                        '$' | '`' => return None,
                        '\\' => {
                            if let Some(next) = chars.next() {
                                out.push(next);
                            }
                        }
                        q => out.push(q),
                    }
                }
            }
            c => out.push(c),
        }
    }
    Some(out)
}

fn push(tokens: &mut Vec<Token>, start: usize, end: usize, kind: Kind) {
    if end > start {
        tokens.push(Token { start, end, kind });
    }
}

/// The parts of a double-quoted string from its opening quote at `start` to
/// `end`: the string, with the variables in it picked out.
fn push_double(tokens: &mut Vec<Token>, b: &[u8], start: usize, end: usize) {
    let mut seg = start;
    let mut m = start + 1;
    while m < end {
        if b[m] == b'\\' {
            m += 2;
            continue;
        }
        if b[m] == b'$' {
            let len = variable_len(b, m).min(end - m);
            if len > 1 {
                push(tokens, seg, m, Kind::String);
                push(tokens, m, m + len, Kind::Variable);
                m += len;
                seg = m;
                continue;
            }
        }
        m += 1;
    }
    push(tokens, seg, end, Kind::String);
}

/// The parts of the word `[start, end)`, its plain text of kind `plain`.
fn push_word(tokens: &mut Vec<Token>, b: &[u8], start: usize, end: usize, plain: Kind) {
    let mut seg = start;
    let mut k = start;
    while k < end {
        match b[k] {
            b'\\' => k = (k + 2).min(end),
            b'\'' => {
                let q = skip_single(b, k).min(end);
                push(tokens, seg, k, plain);
                push(tokens, k, q, Kind::String);
                k = q;
                seg = k;
            }
            b'"' => {
                let q = skip_escaped(b, k, b'"').min(end);
                push(tokens, seg, k, plain);
                push_double(tokens, b, k, q);
                k = q;
                seg = k;
            }
            b'$' if k + 1 < end && b[k + 1] == b'\'' => {
                let q = skip_escaped(b, k + 1, b'\'').min(end);
                push(tokens, seg, k, plain);
                push(tokens, k, q, Kind::String);
                k = q;
                seg = k;
            }
            b'$' => {
                let len = variable_len(b, k).min(end - k);
                if len > 1 {
                    push(tokens, seg, k, plain);
                    push(tokens, k, k + len, Kind::Variable);
                    k += len;
                    seg = k;
                } else {
                    k += 1;
                }
            }
            _ => k += 1,
        }
    }
    push(tokens, seg, end, plain);
}

/// Read a command line.
pub fn parse(line: &str) -> Parsed {
    let b = line.as_bytes();
    let n = b.len();
    let mut parsed = Parsed::default();
    let mut command_next = true;
    let mut target_next = false;
    let mut i = 0;
    while i < n {
        let c = b[i];
        if c == b' ' || c == b'\t' {
            i += 1;
            continue;
        }
        if c == b'#' {
            push(&mut parsed.tokens, i, n, Kind::Comment);
            break;
        }
        if let Some(len) = operator_len(b, i) {
            let end = (i + len).min(n);
            push(&mut parsed.tokens, i, end, Kind::Operator);
            let op = &line[i..end];
            if op.contains('<') || op.contains('>') {
                target_next = !redirect_is_whole(op);
            } else {
                target_next = false;
                command_next = op != ")";
            }
            i = end;
            continue;
        }

        let end = word_end(b, i).max(i + 1).min(n);
        let raw = &line[i..end];
        if raw == "{" || raw == "}" {
            push(&mut parsed.tokens, i, end, Kind::Operator);
            command_next = raw == "{";
            i = end;
            continue;
        }

        if target_next {
            target_next = false;
            push_word(&mut parsed.tokens, b, i, end, Kind::Word);
            parsed.words.push(Word {
                start: i,
                end,
                role: Role::Target,
                value: plain_value(raw),
            });
        } else if command_next {
            if let Some(len) = assignment_len(raw) {
                push(&mut parsed.tokens, i, i + len, Kind::Variable);
                push_word(&mut parsed.tokens, b, i + len, end, Kind::Word);
                parsed.words.push(Word {
                    start: i,
                    end,
                    role: Role::Assignment,
                    value: None,
                });
            } else if raw.len() > 1 && raw.starts_with('-') {
                // an option of the word before (sudo -E make): a command still follows
                push_word(&mut parsed.tokens, b, i, end, Kind::Option);
                parsed.words.push(Word {
                    start: i,
                    end,
                    role: Role::Option,
                    value: None,
                });
            } else {
                push_word(&mut parsed.tokens, b, i, end, Kind::Command);
                let value = plain_value(raw);
                command_next = match &value {
                    Some(v) => BEFORE_A_COMMAND.contains(&v.as_str()),
                    None => false,
                };
                parsed.words.push(Word {
                    start: i,
                    end,
                    role: Role::Command,
                    value,
                });
            }
        } else if raw.len() > 1 && raw.starts_with('-') {
            push_word(&mut parsed.tokens, b, i, end, Kind::Option);
            parsed.words.push(Word {
                start: i,
                end,
                role: Role::Option,
                value: None,
            });
        } else {
            push_word(&mut parsed.tokens, b, i, end, Kind::Word);
            parsed.words.push(Word {
                start: i,
                end,
                role: Role::Argument,
                value: plain_value(raw),
            });
        }
        i = end;
    }
    parsed
}

#[cfg(test)]
mod tests {
    use super::Kind::*;
    use super::*;

    /// The parts of a line as (text, kind).
    fn parts(line: &str) -> Vec<(&str, Kind)> {
        parse(line)
            .tokens
            .iter()
            .map(|t| (&line[t.start..t.end], t.kind))
            .collect()
    }

    /// The words of a line as (text, role).
    fn roles(line: &str) -> Vec<(&str, Role)> {
        parse(line)
            .words
            .iter()
            .map(|w| (&line[w.start..w.end], w.role))
            .collect()
    }

    #[test]
    fn a_command_its_options_and_arguments() {
        assert_eq!(
            parts("git commit -m 'a message' --amend file.txt"),
            vec![
                ("git", Command),
                ("commit", Word),
                ("-m", Option),
                ("'a message'", String),
                ("--amend", Option),
                ("file.txt", Word),
            ]
        );
        assert_eq!(parts(""), vec![]);
        assert_eq!(parts("   "), vec![]);
        assert_eq!(
            parts("ls -"),
            vec![("ls", Command), ("-", Word)],
            "a lone dash is a file"
        );
    }

    #[test]
    fn commands_after_the_signs_between_them() {
        assert_eq!(
            parts("make && make test || echo no; ls | wc -l &"),
            vec![
                ("make", Command),
                ("&&", Operator),
                ("make", Command),
                ("test", Word),
                ("||", Operator),
                ("echo", Command),
                ("no", Word),
                (";", Operator),
                ("ls", Command),
                ("|", Operator),
                ("wc", Command),
                ("-l", Option),
                ("&", Operator),
            ]
        );
        assert_eq!(
            parts("(cd /tmp && ls)"),
            vec![
                ("(", Operator),
                ("cd", Command),
                ("/tmp", Word),
                ("&&", Operator),
                ("ls", Command),
                (")", Operator),
            ]
        );
        assert_eq!(
            parts("{ a; }"),
            vec![
                ("{", Operator),
                ("a", Command),
                (";", Operator),
                ("}", Operator)
            ]
        );
    }

    #[test]
    fn words_before_a_command() {
        assert_eq!(
            roles("sudo -E make install"),
            vec![
                ("sudo", Role::Command),
                ("-E", Role::Option),
                ("make", Role::Command),
                ("install", Role::Argument),
            ]
        );
        assert_eq!(
            parts("if true; then echo yes; fi"),
            vec![
                ("if", Command),
                ("true", Command),
                (";", Operator),
                ("then", Command),
                ("echo", Command),
                ("yes", Word),
                (";", Operator),
                ("fi", Command),
            ]
        );
        assert_eq!(
            parts("LANG=C LC_ALL=\"C\" sort x"),
            vec![
                ("LANG=", Variable),
                ("C", Word),
                ("LC_ALL=", Variable),
                ("\"C\"", String),
                ("sort", Command),
                ("x", Word),
            ]
        );
        assert_eq!(roles("A=1")[0].1, Role::Assignment);
        assert_eq!(
            roles("ls A=1")[1].1,
            Role::Argument,
            "only before a command"
        );
    }

    #[test]
    fn strings_and_variables() {
        assert_eq!(
            parts("echo \"home is $HOME and ${USER}!\" $? $'a\\'b' pre$X.txt"),
            vec![
                ("echo", Command),
                ("\"home is ", String),
                ("$HOME", Variable),
                (" and ", String),
                ("${USER}", Variable),
                ("!\"", String),
                ("$?", Variable),
                ("$'a\\'b'", String),
                ("pre", Word),
                ("$X", Variable),
                (".txt", Word),
            ]
        );
        assert_eq!(
            parts("echo 'never closed"),
            vec![("echo", Command), ("'never closed", String)],
            "a string still being typed"
        );
        assert_eq!(
            parts("echo \"a \\\" b\" c"),
            vec![("echo", Command), ("\"a \\\" b\"", String), ("c", Word)]
        );
        assert_eq!(
            parts("echo a\\ b"),
            vec![("echo", Command), ("a\\ b", Word)]
        );
        assert_eq!(parts("echo $"), vec![("echo", Command), ("$", Word)]);
        assert_eq!(
            parts("echo ${never"),
            vec![("echo", Command), ("${never", Variable)]
        );
    }

    #[test]
    fn substitutions() {
        assert_eq!(
            parts("echo $(date +%s) `id -u`"),
            vec![
                ("echo", Command),
                ("$(", Operator),
                ("date", Command),
                ("+%s", Word),
                (")", Operator),
                ("`", Operator),
                ("id", Command),
                ("-u", Option),
                ("`", Operator),
            ]
        );
    }

    #[test]
    fn redirections() {
        assert_eq!(
            parts("make > out.log 2>&1 < in >> more 2> err &> all"),
            vec![
                ("make", Command),
                (">", Operator),
                ("out.log", Word),
                ("2>&1", Operator),
                ("<", Operator),
                ("in", Word),
                (">>", Operator),
                ("more", Word),
                ("2>", Operator),
                ("err", Word),
                ("&>", Operator),
                ("all", Word),
            ]
        );
        assert_eq!(
            roles("cat < in > out"),
            vec![
                ("cat", Role::Command),
                ("in", Role::Target),
                ("out", Role::Target)
            ]
        );
        assert_eq!(
            roles("> out echo hi"),
            vec![
                ("out", Role::Target),
                ("echo", Role::Command),
                ("hi", Role::Argument)
            ],
            "a redirection first: the command still follows"
        );
        assert_eq!(
            parts("cat <<< text"),
            vec![("cat", Command), ("<<<", Operator), ("text", Word)]
        );
        assert_eq!(
            parts("echo 2 3"),
            vec![("echo", Command), ("2", Word), ("3", Word)],
            "a number is a file descriptor only before a redirection"
        );
    }

    #[test]
    fn comments() {
        assert_eq!(
            parts("ls # all of it; rm -rf"),
            vec![("ls", Command), ("# all of it; rm -rf", Comment)]
        );
        assert_eq!(
            parts("# only a comment"),
            vec![("# only a comment", Comment)]
        );
        assert_eq!(
            parts("echo a#b"),
            vec![("echo", Command), ("a#b", Word)],
            "inside a word it is no comment"
        );
    }

    #[test]
    fn values() {
        assert_eq!(plain_value("git"), Some("git".to_string()));
        assert_eq!(
            plain_value("'my file'.txt"),
            Some("my file.txt".to_string())
        );
        assert_eq!(plain_value("\"a b\"/c\\ d"), Some("a b/c d".to_string()));
        assert_eq!(plain_value("$HOME/bin"), None);
        assert_eq!(plain_value("\"$HOME\""), None);
        assert_eq!(plain_value("*.txt"), None);
        assert_eq!(plain_value("file{1,2}"), None);
        let p = parse("'/usr/bin/my prog' x");
        assert_eq!(p.words[0].role, Role::Command);
        assert_eq!(p.words[0].value, Some("/usr/bin/my prog".to_string()));
    }

    #[test]
    fn builtins() {
        assert!(is_builtin("cd"));
        assert!(is_builtin("[["));
        assert!(is_builtin("fi"));
        assert!(!is_builtin("git"));
        assert!(!is_builtin(""));
    }

    #[test]
    fn text_that_is_not_ascii() {
        assert_eq!(
            parts("echo \u{17e}lu\u{165}ou\u{10d}k\u{fd} '\u{4e2d}\u{6587}' # \u{e1}no"),
            vec![
                ("echo", Command),
                ("\u{17e}lu\u{165}ou\u{10d}k\u{fd}", Word),
                ("'\u{4e2d}\u{6587}'", String),
                ("# \u{e1}no", Comment),
            ]
        );
    }

    #[test]
    fn nothing_overlaps_and_nothing_is_out_of_the_line() {
        for line in [
            "a\\",
            "\"",
            "'",
            "$",
            "${",
            "$'",
            "2>",
            ">&",
            "&>>",
            "a=\"",
            "x $(",
            "\\",
            "echo \"$",
            "echo \"\\",
            "<<<",
            "1",
            "12>",
        ] {
            let p = parse(line);
            let mut at = 0;
            for t in &p.tokens {
                assert!(t.start >= at, "{:?} overlaps in {:?}", t, line);
                assert!(t.end > t.start, "{:?} is empty in {:?}", t, line);
                assert!(t.end <= line.len(), "{:?} is out of {:?}", t, line);
                assert!(line.is_char_boundary(t.start) && line.is_char_boundary(t.end));
                at = t.end;
            }
            for w in &p.words {
                assert!(w.start < w.end && w.end <= line.len());
            }
        }
    }
}
