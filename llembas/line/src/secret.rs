//! Does a command line look as if it holds a secret?
//!
//! A line that does is not sent to LLeMbas for a completion and is not kept in
//! the terminal's own history of commands (so it is never offered back, nor
//! sent as context later). The rule errs on the side of not sending: a line
//! taken for one that holds a secret costs a suggestion, the other mistake
//! puts a password in a request.
//!
//! The same rules, in the same order, are `core.looks_secret` of the Lua
//! layer, which keeps such a command out of a context file. Both are held to
//! one table of cases, `llembas/tests/secrets.txt`: lines that must be taken
//! for a secret, and ordinary commands that must not.
//!
//! What is looked for, in this order:
//!
//! 1. a key by its well-known beginning (`sk-`, `ghp_`, `github_pat_`,
//!    `glpat-`, `xoxb-`…, `AKIA…`, `-----BEGIN … PRIVATE KEY`);
//! 2. a header that carries a credential (`Authorization:`, `Bearer …`,
//!    `Basic …`);
//! 3. a URL with a name and a password (`scheme://user:pass@host`);
//! 4. `name=value` and `name: value` where the name says what the value is
//!    (password, passwd, passphrase, secret, token, credential; key, auth and
//!    pwd too, unless the value is plainly a path or a number) - an
//!    assignment, an export, an option with `=`, a header, a field of JSON, a
//!    part of a query;
//! 5. an option whose value is a word of its own (`--password x`,
//!    `--token x`, `--api-key x`), a program's own way of taking a password
//!    (`mysql -pX`, `sshpass -p X`, `redis-cli -a X`, `unzip -P X`…), and
//!    `user:pass` given to `curl -u` and its like;
//! 6. a line that feeds a password to a program (`… | sudo -S`, `chpasswd`,
//!    `--password-stdin`, `openssl … pass:X`, `htpasswd -b`);
//! 7. a long word that looks random: 32 or more of `[A-Za-z0-9+/=_-]` with a
//!    small letter, a capital and two digits in it, and at most two slashes.
//!
//! A value that is a reference to a variable (`$TOKEN`, `"$TOKEN"`,
//! `$(command)`) is not a secret on the line, and neither is a name with no
//! value (`export TOKEN`, `--password` alone, which asks).
//!
//! What it cannot know: a password given as a plain argument of a program it
//! has never heard of, and a key that has only its shape to tell it by while
//! less of it stands on the line than the rule needs.

/// In words, for the person: why the line was not asked about.
pub const SENTENCE: &str = "the line looks like it holds a secret";

fn at(s: &[u8], i: usize) -> Option<u8> {
    s.get(i).copied()
}

fn before(s: &[u8], i: usize) -> Option<u8> {
    if i == 0 {
        None
    } else {
        s.get(i - 1).copied()
    }
}

fn is_alnum(b: Option<u8>) -> bool {
    b.map_or(false, |b| b.is_ascii_alphanumeric())
}

fn is_digit(b: Option<u8>) -> bool {
    b.map_or(false, |b| b.is_ascii_digit())
}

fn is_space(b: Option<u8>) -> bool {
    matches!(b, Some(b' ') | Some(b'\t') | Some(b'\n') | Some(b'\r'))
}

/// `[A-Za-z0-9_-]`
fn is_word(b: Option<u8>) -> bool {
    b.map_or(false, |b| {
        b.is_ascii_alphanumeric() || b == b'_' || b == b'-'
    })
}

/// A byte of a name in the lowered line: `[a-z0-9_.-]`
fn is_name(b: Option<u8>) -> bool {
    b.map_or(false, |b| {
        b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'.' || b == b'-'
    })
}

fn is_quote(b: Option<u8>) -> bool {
    matches!(b, Some(b'"') | Some(b'\''))
}

/// Every place `needle` starts in `hay`.
fn find_all(hay: &[u8], needle: &[u8]) -> Vec<usize> {
    let mut found = Vec::new();
    if needle.is_empty() || hay.len() < needle.len() {
        return found;
    }
    for i in 0..=hay.len() - needle.len() {
        if &hay[i..i + needle.len()] == needle {
            found.push(i);
        }
    }
    found
}

/// The beginning, and the fewest characters after it. Few where the
/// beginning itself is unmistakable: a key typed by hand is then known for
/// one after its first characters, before most of it stands on the line.
const BEGINNINGS: &[(&str, usize)] = &[
    ("sk-proj-", 1),
    ("sk-ant-", 1),
    ("sk-", 20),
    ("ghp_", 8),
    ("gho_", 8),
    ("ghu_", 8),
    ("ghs_", 8),
    ("ghr_", 8),
    ("github_pat_", 1),
    ("glpat-", 1),
    ("xoxb-", 4),
    ("xoxa-", 4),
    ("xoxp-", 4),
    ("xoxr-", 4),
    ("xoxs-", 4),
];

/// 1. A key by its well-known beginning.
fn beginning(line: &[u8]) -> bool {
    for (prefix, least) in BEGINNINGS {
        for i in find_all(line, prefix.as_bytes()) {
            if is_alnum(before(line, i)) {
                continue;
            }
            let mut n = 0;
            while is_word(at(line, i + prefix.len() + n)) {
                n += 1;
            }
            if n >= *least {
                return true;
            }
        }
    }
    for prefix in ["AKIA", "ASIA"] {
        for i in find_all(line, prefix.as_bytes()) {
            if is_alnum(before(line, i)) {
                continue;
            }
            let mut n = 0;
            while at(line, i + prefix.len() + n)
                .map_or(false, |b| b.is_ascii_uppercase() || b.is_ascii_digit())
            {
                n += 1;
            }
            if n >= 16 {
                return true;
            }
        }
    }
    !find_all(line, b"-----BEGIN").is_empty() && !find_all(line, b"PRIVATE KEY").is_empty()
}

/// 2. A header that carries a credential.
fn header(line: &[u8], lower: &[u8]) -> bool {
    if let Some(i) = find_all(lower, b"authorization:").first().copied() {
        let mut p = i + "authorization:".len();
        while at(lower, p) == Some(b' ') {
            p += 1;
        }
        // past the scheme, when there is one: "Bearer …", "Basic …", "token …"
        let mut q = p;
        while is_alnum(at(lower, q)) {
            q += 1;
        }
        if q > p && at(lower, q) == Some(b' ') {
            p = q + 1;
        }
        // something stands there, and it is not a variable to be filled in
        let c = at(lower, p);
        if c.is_some() && !is_space(c) && !is_quote(c) && c != Some(b'$') {
            return true;
        }
    }
    for i in find_all(lower, b"bearer ") {
        if is_alnum(before(lower, i)) {
            continue;
        }
        let mut n = 0;
        // [A-Za-z0-9._~+/=-]
        while at(line, i + 7 + n).map_or(false, |b| {
            b.is_ascii_alphanumeric()
                || b == b'_'
                || b == b'-'
                || b == b'.'
                || b == b'~'
                || b == b'+'
                || b == b'/'
                || b == b'='
        }) {
            n += 1;
        }
        if n >= 8 {
            return true;
        }
    }
    for i in find_all(lower, b"basic ") {
        if is_alnum(before(lower, i)) {
            continue;
        }
        let mut n = 0;
        let mut marked = false;
        // [A-Za-z0-9+/=]
        while let Some(b) = at(line, i + 6 + n) {
            if !(b.is_ascii_alphanumeric() || b == b'+' || b == b'/' || b == b'=') {
                break;
            }
            marked = marked || b.is_ascii_digit() || b == b'=';
            n += 1;
        }
        if n >= 12 && marked {
            return true;
        }
    }
    false
}

/// 3. A URL with a name and a password in it: `scheme://user:pass@host`.
/// And one still being typed, where the `@` has not come yet:
/// `scheme://user:pa` - told from `host:port` by what follows the colon not
/// being a number (an image reference, `docker://name:tag`, is the one thing
/// let through).
fn url(line: &[u8], lower: &[u8]) -> bool {
    for i in find_all(line, b"://") {
        let start = i + 3;
        let mut end = start;
        // to the end of the authority: / ? # white space or a quote
        while let Some(b) = at(line, end) {
            if is_space(Some(b)) || b == b'/' || b == b'?' || b == b'#' || is_quote(Some(b)) {
                break;
            }
            end += 1;
        }
        let authority = &line[start..end];
        let colon = match authority.iter().position(|b| *b == b':') {
            Some(k) => k,
            None => continue,
        };
        match authority.iter().rposition(|b| *b == b'@') {
            Some(at_sign) => {
                if colon >= 1 && colon + 2 <= at_sign && authority[colon + 1] != b'$' {
                    return true;
                }
            }
            None => {
                if colon == 0 || colon + 1 >= authority.len() || authority[0] == b'[' {
                    continue;
                }
                let mut s = i;
                while s > 0 && is_name(at(lower, s - 1)) {
                    s -= 1;
                }
                let scheme = &lower[s..i];
                let rest = &authority[colon + 1..];
                if scheme != b"docker"
                    && scheme != b"oci"
                    && rest[0] != b'$'
                    && rest.iter().any(|b| !b.is_ascii_digit())
                {
                    return true;
                }
            }
        }
    }
    false
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    /// The name says outright that the value is a secret.
    Strong,
    /// It may be one (a key, an auth, a pwd): a value that is plainly a path
    /// or a number is let through.
    Weak,
}

const STRONG_NAMES: &[&str] = &[
    "password",
    "passwd",
    "passphrase",
    "secret",
    "token",
    "credential",
];

fn has_part(name: &str, part: &str) -> bool {
    name.split(|c: char| c == '-' || c == '_' || c == '.')
        .any(|piece| piece == part)
}

/// Is this name (lowered) one a secret is kept under? `sep` is `=` for
/// `name=value` and `:` for `name: value`.
fn name_kind(run: &str, sep: u8) -> Option<Kind> {
    let option = run.starts_with('-');
    let name = run.trim_start_matches(|c: char| c == '-' || c == '.');
    if name.is_empty() || name == "pwd" || name == "oldpwd" {
        return None;
    }
    if option && name.starts_with("no-") {
        return None;
    }
    if STRONG_NAMES.iter().any(|word| name.contains(*word)) {
        return Some(Kind::Strong);
    }
    let weak = if sep == b':' {
        (name.contains("key") && name.contains("api")) || has_part(name, "auth")
    } else if option {
        has_part(name, "key")
            || has_part(name, "apikey")
            || has_part(name, "auth")
            || has_part(name, "pwd")
            || has_part(name, "pass")
    } else {
        name.contains("key") || name.contains("auth") || name.contains("pwd")
    };
    if weak {
        Some(Kind::Weak)
    } else {
        None
    }
}

/// Does a value stand at `v` that could be the secret itself? Not nothing,
/// not a reference to a variable (`$NAME`, outside single quotes), and for a
/// weak name not a path and not a number.
fn value_at(line: &[u8], v: usize, kind: Kind) -> bool {
    let mut v = v;
    let mut quote = None;
    if is_quote(at(line, v)) {
        quote = at(line, v);
        v += 1;
    }
    let c = match at(line, v) {
        Some(c) => c,
        None => return false,
    };
    if is_space(Some(c)) || is_quote(Some(c)) {
        return false;
    }
    if c == b'$' && quote != Some(b'\'') {
        return false;
    }
    if kind == Kind::Weak {
        let d = at(line, v + 1);
        if c == b'/' || c == b'~' || (c == b'.' && (d == Some(b'/') || d == Some(b'.'))) {
            return false;
        }
        // a number is a column or a count, not a key
        let mut e = v;
        while at(line, e).map_or(false, |b| b.is_ascii_digit() || b == b',' || b == b'.') {
            e += 1;
        }
        let after = at(line, e);
        if e > v && (after.is_none() || is_space(after) || is_quote(after)) {
            return false;
        }
    }
    true
}

/// 4. `name=value` and `name: value`, wherever they stand.
fn assignment(line: &[u8], lower: &[u8]) -> bool {
    let n = lower.len();
    let mut i = 0;
    while i < n {
        if !is_name(at(lower, i)) {
            i += 1;
            continue;
        }
        // the run of the name: i..=j
        let mut j = i;
        while is_name(at(lower, j + 1)) {
            j += 1;
        }
        let mut p = j + 1;
        let quoted = is_quote(at(lower, p));
        if quoted {
            p += 1;
        }
        let sep = at(lower, p);
        if sep == Some(b'=') || sep == Some(b':') {
            let sep = sep.unwrap_or(b'=');
            let run = std::str::from_utf8(&lower[i..=j]).unwrap_or("");
            if let Some(kind) = name_kind(run, sep) {
                let mut v = p + 1;
                let mut ok = true;
                if sep == b':' {
                    let spaced = at(lower, v) == Some(b' ');
                    if spaced {
                        v += 1;
                    }
                    // name:value with nothing between is a header only when
                    // it looks like one; host:port and image:tag are far
                    // more common
                    ok = (spaced || quoted || run.starts_with("x-")) && at(lower, v) != Some(b'/');
                }
                if ok && value_at(line, v, kind) {
                    return true;
                }
            }
        }
        i = j + 1;
    }
    false
}

fn unquoted(token: &str) -> &str {
    let first = match token.as_bytes().first().copied() {
        Some(q) if q == b'"' || q == b'\'' => q,
        _ => return token,
    };
    let rest = &token[1..];
    if rest.as_bytes().last().copied() == Some(first) {
        &rest[..rest.len() - 1]
    } else {
        rest
    }
}

/// `user:pass`, as curl's `-u` takes it.
fn is_user_pass(value: &str) -> bool {
    let v = unquoted(value);
    let colon = match v.find(':') {
        Some(colon) => colon,
        None => return false,
    };
    if colon == 0 || colon + 1 >= v.len() || v.as_bytes()[colon + 1] == b'$' {
        return false;
    }
    let digits = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
    !(digits(&v[..colon]) && digits(&v[colon + 1..]))
}

const STRONG_PARTS: &[&str] = &[
    "password",
    "passwd",
    "passphrase",
    "pass",
    "token",
    "secret",
    "apikey",
    "credential",
    "credentials",
];

/// The programs, the option, whether the value may be attached (`-pVALUE`)
/// and whether it may stand apart (`-p VALUE`).
const CLIENTS: &[(&[&str], &str, bool, bool)] = &[
    (
        &[
            "mysql",
            "mariadb",
            "mysqldump",
            "mariadb-dump",
            "mysqladmin",
            "mariadb-admin",
            "mysqlimport",
            "mysqlcheck",
            "mysqlsh",
            "mycli",
        ],
        "-p",
        true,
        false,
    ),
    (&["sshpass"], "-p", true, true),
    (
        &["7z", "7za", "7zr", "7zz", "rar", "unrar"],
        "-p",
        true,
        false,
    ),
    (&["zip", "unzip"], "-P", true, true),
    (
        &["redis-cli", "valkey-cli", "redis-benchmark"],
        "-a",
        false,
        true,
    ),
    (
        &[
            "ldapsearch",
            "ldapmodify",
            "ldapadd",
            "ldapdelete",
            "ldapwhoami",
            "ldappasswd",
        ],
        "-w",
        true,
        true,
    ),
    (
        &[
            "mongo",
            "mongosh",
            "mongodump",
            "mongorestore",
            "mongoexport",
            "mongoimport",
        ],
        "-p",
        true,
        true,
    ),
    (&["mosquitto_pub", "mosquitto_sub"], "-P", false, true),
    (&["login"], "-p", true, true),
];

const USER_PASS_CLIENTS: &[&str] = &["curl", "wget", "http", "https", "xh", "aria2c", "ab", "svn"];
const USER_PASS_OPTIONS: &[&str] = &["-u", "--user", "--proxy-user", "-U", "-A", "-a"];

/// 5 and 6. Options whose value is a word of its own, a program's own way of
/// taking a password, and lines that feed one to a program.
fn words(line: &str, lower: &str) -> bool {
    let tokens: Vec<&str> = line.split_ascii_whitespace().collect();
    let lowered: Vec<&str> = lower.split_ascii_whitespace().collect();
    let has = |name: &str| {
        lowered
            .iter()
            .any(|token| unquoted(token).rsplit('/').next() == Some(name))
    };
    for (i, token) in lowered.iter().enumerate() {
        let token: &str = token;
        if token == "--password-stdin" {
            return true;
        }
        if token.starts_with("--") && !token.contains('=') && !token[2..].starts_with("no-") {
            let mut kind: Option<Kind> = None;
            let mut parts = 0;
            let mut key = false;
            for piece in token[2..].split(|c: char| c == '-' || c == '_') {
                if piece.is_empty() {
                    continue;
                }
                parts += 1;
                if STRONG_PARTS.contains(&piece) {
                    kind = Some(Kind::Strong);
                } else if piece == "auth" || piece == "pwd" {
                    kind = kind.or(Some(Kind::Weak));
                } else if piece == "key" {
                    key = true;
                }
            }
            if key && parts >= 2 {
                kind = kind.or(Some(Kind::Weak));
            }
            if let (Some(kind), Some(value)) = (kind, tokens.get(i + 1)) {
                if !value.starts_with('-') && value_at(value.as_bytes(), 0, kind) {
                    return true;
                }
            }
        }
        // openssl's -passin pass:…
        if let Some(plain) = tokens.get(i).map(|token| unquoted(token)) {
            if plain.len() > 5 && plain.starts_with("pass:") {
                return true;
            }
        }
    }
    for (programs, flag, attached, apart) in CLIENTS {
        if !programs.iter().any(|program| has(*program)) {
            continue;
        }
        for (i, token) in tokens.iter().enumerate() {
            let token: &str = token;
            if token == *flag {
                if let Some(value) = tokens.get(i + 1) {
                    if *apart
                        && !value.starts_with('-')
                        && value_at(value.as_bytes(), 0, Kind::Strong)
                    {
                        return true;
                    }
                }
            } else if *attached && token.starts_with(*flag) && !token.starts_with("--") {
                return true;
            }
        }
    }
    if USER_PASS_CLIENTS.iter().any(|program| has(*program)) {
        for (i, token) in tokens.iter().enumerate() {
            let token: &str = token;
            if USER_PASS_OPTIONS.contains(&token) {
                if tokens.get(i + 1).map_or(false, |value| is_user_pass(value)) {
                    return true;
                }
            } else if let Some(rest) = token.strip_prefix("--user=") {
                if is_user_pass(rest) {
                    return true;
                }
            } else if let Some(rest) = token.strip_prefix("--proxy-user=") {
                if is_user_pass(rest) {
                    return true;
                }
            } else if token.len() > 2 && token.starts_with("-u") && is_user_pass(&token[2..]) {
                return true;
            }
        }
    }
    if has("chpasswd") {
        return true;
    }
    let dash_s = tokens.iter().any(|token| *token == "-S");
    let stdin = tokens.iter().any(|token| *token == "--stdin");
    let flag_b = tokens.iter().any(|token| {
        let bytes = token.as_bytes();
        bytes.len() >= 2
            && bytes[0] == b'-'
            && bytes[1..].iter().all(|b| b.is_ascii_alphabetic())
            && bytes[1..].contains(&b'b')
    });
    (has("sudo") && dash_s) || (has("passwd") && stdin) || (has("htpasswd") && flag_b)
}

/// 7. A long word that looks random.
fn random(line: &[u8]) -> bool {
    let in_run = |b: u8| {
        b.is_ascii_alphanumeric() || b == b'_' || b == b'-' || b == b'+' || b == b'/' || b == b'='
    };
    let mut i = 0;
    while i < line.len() {
        if !in_run(line[i]) {
            i += 1;
            continue;
        }
        let mut j = i;
        let mut small = false;
        let mut capital = false;
        let mut digits = 0usize;
        let mut slashes = 0usize;
        while j < line.len() && in_run(line[j]) {
            let b = line[j];
            if b.is_ascii_lowercase() {
                small = true;
            } else if b.is_ascii_uppercase() {
                capital = true;
            } else if b.is_ascii_digit() {
                digits += 1;
            } else if b == b'/' {
                slashes += 1;
            }
            j += 1;
        }
        if j - i >= 32 && small && capital && digits >= 2 && slashes <= 2 {
            return true;
        }
        i = j;
    }
    false
}

/// Does this command line look as if it holds a secret?
pub fn looks_secret(line: &str) -> bool {
    if line.is_empty() {
        return false;
    }
    let lower = line.to_ascii_lowercase();
    beginning(line.as_bytes())
        || header(line.as_bytes(), lower.as_bytes())
        || url(line.as_bytes(), lower.as_bytes())
        || assignment(line.as_bytes(), lower.as_bytes())
        || words(line, &lower)
        || random(line.as_bytes())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The table both implementations are held to: `+ ` before a line that
    /// holds a secret, `- ` before one that does not.
    const TABLE: &str = include_str!("../../tests/secrets.txt");

    #[test]
    fn the_table_of_cases() {
        let mut held = 0;
        let mut ordinary = 0;
        let mut wrong = Vec::new();
        for line in TABLE.lines() {
            let (want, text) = if let Some(text) = line.strip_prefix("+ ") {
                (true, text)
            } else if let Some(text) = line.strip_prefix("- ") {
                (false, text)
            } else {
                continue;
            };
            if want {
                held += 1;
            } else {
                ordinary += 1;
            }
            if looks_secret(text) != want {
                wrong.push(format!(
                    "{} {}",
                    if want {
                        "missed:"
                    } else {
                        "taken for a secret:"
                    },
                    text
                ));
            }
        }
        assert!(
            held >= 80 && ordinary >= 150,
            "the table was read: {} and {} cases",
            held,
            ordinary
        );
        assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    }

    #[test]
    fn a_secret_is_known_from_its_first_character() {
        // What is typed, a character at a time. The line is asked about at
        // every pause, so from the first character of the value on it must
        // be taken for a secret: nothing of the value may be on a line that
        // still passes. Each case: the line, and where its value starts.
        for (line, value_from) in [
            ("export GITHUB_TOKEN=abc123", 20),
            ("mysql -u root -pS3cret", 16),
            ("curl -u alice:hunter2 https://example.org", 14),
            ("curl -H \"Authorization: Bearer abc123def\"", 31),
            ("cli --password hunter2", 15),
            ("psql postgres://app:hunter2@db/shop", 20),
            ("curl \"https://example.org/api?access_token=abc123\"", 43),
        ] {
            for end in (value_from + 1)..=line.len() {
                let typed = &line[..end];
                assert!(looks_secret(typed), "typed so far: {:?}", typed);
            }
        }
        // and before the value there is nothing to keep back
        for typed in [
            "export GITHUB_TOKEN=",
            "export GITHUB_TOK",
            "mysql -u root -p",
            "curl -u alice",
            "curl -u alice:",
            "cli --password ",
            "psql postgres://app",
            "psql postgres://app:",
            "curl http://localhost:80",
        ] {
            assert!(!looks_secret(typed), "typed so far: {:?}", typed);
        }
    }

    #[test]
    fn text_that_is_not_ascii_is_only_text() {
        assert!(!looks_secret("echo žltý kôň"));
        assert!(!looks_secret("echo \u{4e2d}\u{6587}=\u{4e2d}"));
        assert!(looks_secret("export HESLO_TOKEN=žltý"));
        assert!(!looks_secret(""));
        assert!(!looks_secret("   "));
    }
}
