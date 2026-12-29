//! Texts for the window
use std::{env, path::Path};
use wayland_shell_protocol::Row;

/// Characters and lines of a body that are shown, `beginning` cuts there. The shell stands still while it lays out a
/// text, a third of a second for this much, and draws no more of it either
pub const SHOWN: (usize, usize) = (20_000, 1_000);

/// One line without control characters and without several spaces in a row, for what other people write. Unicode has two
/// line breaks that are no control characters
pub fn clean(text: &str) -> String {
    text.split(|c: char| c.is_control() || matches!(c, ' ' | '\u{2028}' | '\u{2029}')).filter(|part| !part.is_empty()).collect::<Vec<_>>().join(" ")
}

/// With `…` as the last of `most` characters if it is longer
pub fn cut(text: &str, most: usize) -> String {
    if text.chars().count() > most { text.chars().take(most - 1).chain(['…']).collect() } else { text.into() }
}

/// So many characters and lines, and `…` if there is more
pub fn beginning(text: &str, (most, lines): (usize, usize)) -> String {
    let mut ends = 0;
    for (n, (at, c)) in text.char_indices().enumerate() {
        if n == most || ends == lines { return text[..at].trim_end().to_string() + "…" }
        if matches!(c, '\n' | '\r' | '\u{2029}') { ends += 1 }
    }
    text.into()
}

/// A path as people write it, with `~`
pub fn path(path: &Path) -> String {
    match env::home_dir().and_then(|home| path.strip_prefix(home).ok().map(Path::to_path_buf)) { Some(rest) => format!("~/{}", rest.display()), None => path.display().to_string() }
}

/// Every word is in the title or in the keywords, for a menu that searches its own rows
pub fn fits(row: &Row, text: &str) -> bool {
    let (title, more) = (row.title.to_lowercase(), row.keywords.as_deref().unwrap_or_default().to_lowercase());
    text.to_lowercase().split_whitespace().all(|word| title.contains(word) || more.contains(word))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_line() {
        assert_eq!(clean(" a\n\tb   c\u{1f}\u{2028}d\u{2029}"), "a b c d");
        assert_eq!((cut("äöü", 3), cut("äöüß", 3)), ("äöü".into(), "äö…".into()));
    }

    #[test]
    fn long_texts() {
        assert_eq!(beginning("äöü\nab", (6, 2)), "äöü\nab");
        assert_eq!(beginning("äöü\nab", (5, 2)), "äöü\na…");
        assert_eq!(beginning("a\nb\nc", (9, 2)), "a\nb…");
    }

    #[test]
    fn words() {
        let row = Row { keywords: Some("Kitchen Light".into()), ..Row::new("a", "Über Night") };
        assert!(["", "über", "kit nig", " light "].iter().all(|text| fits(&row, text)));
        assert!(["knl", "night x"].iter().all(|text| !fits(&row, text)));
    }
}
