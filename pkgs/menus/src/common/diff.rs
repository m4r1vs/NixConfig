//! What a rewrite has changed, word by word
use wayland_shell_protocol::{Mark, Marked};

/// Words with the spaces after them. More than this is no longer compared: the time grows with the square
const MOST: usize = 1500;

fn words(text: &str) -> Vec<&str> {
    text.split_inclusive(char::is_whitespace).collect()
}
/// The same word also with another end of a sentence after it
fn same(a: &str, b: &str) -> bool {
    a.trim_end() == b.trim_end()
}

/// `text` is the new one with what was removed in it, and `added` is where the new words are in the new one alone
pub struct Changes {
    pub text: String,
    pub marks: Vec<Marked>,
    pub added: Vec<Marked>,
}

/// `None` if hardly anything is left of the old text, as all of it would be marked then
pub fn changes(old: &str, new: &str) -> Option<Changes> {
    let (a, b) = (words(old), words(new));
    if a.len() > MOST || b.len() > MOST {
        return None;
    }
    // The longest that both have in common
    let mut table = vec![vec![0u16; b.len() + 1]; a.len() + 1];
    for i in (0..a.len()).rev() {
        for j in (0..b.len()).rev() {
            table[i][j] = if same(a[i], b[j]) {
                table[i + 1][j + 1] + 1
            } else {
                table[i + 1][j].max(table[i][j + 1])
            };
        }
    }
    if usize::from(table[0][0]) * 5 < b.len() * 2 {
        return None;
    }
    let (mut text, mut marks) = (String::new(), Vec::<Marked>::new());
    let (mut i, mut j) = (0, 0);
    let (mut at, mut added) = (0, Vec::<Marked>::new());
    let mut put = |word: &str, mark: Mark| {
        // A word that was the last one has no space, but something may come after it now
        if !text.is_empty() && !text.ends_with(char::is_whitespace) {
            text.push(' ');
        }
        let from = text.len();
        text.push_str(word);
        let to = from + word.trim_end().len();
        if mark == Mark::None || from == to {
            return;
        }
        match marks.last_mut() {
            Some(last) if last.mark == mark && text[last.to..from].trim().is_empty() => {
                last.to = to
            }
            _ => marks.push(Marked { from, to, mark }),
        }
    };
    let mut fresh = |word: &str, new_one: bool| {
        let (from, to) = (at, at + word.trim_end().len());
        at += word.len();
        if !new_one || from == to {
            return;
        }
        match added.last_mut() {
            Some(last) if new[last.to..from].trim().is_empty() => last.to = to,
            _ => added.push(Marked {
                from,
                to,
                mark: Mark::Added,
            }),
        }
    };
    while i < a.len() || j < b.len() {
        if i < a.len() && j < b.len() && same(a[i], b[j]) {
            put(b[j], Mark::None);
            fresh(b[j], false);
            (i, j) = (i + 1, j + 1);
        }
        // What is gone comes before what is there instead
        else if i < a.len() && (j == b.len() || table[i + 1][j] >= table[i][j + 1]) {
            put(a[i], Mark::Removed);
            i += 1;
        } else {
            put(b[j], Mark::Added);
            fresh(b[j], true);
            j += 1;
        }
    }
    Some(Changes { text, marks, added })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn words_that_changed() {
        let of = |old, new| {
            changes(old, new).map(|c| {
                assert_eq!(
                    c.added
                        .iter()
                        .map(|m| &new[m.from..m.to])
                        .collect::<Vec<_>>(),
                    c.marks
                        .iter()
                        .filter(|m| m.mark == Mark::Added)
                        .map(|m| &c.text[m.from..m.to])
                        .collect::<Vec<_>>(),
                );
                c.marks
                    .iter()
                    .map(|m| {
                        format!(
                            "{}{}",
                            if m.mark == Mark::Added { "+" } else { "-" },
                            &c.text[m.from..m.to]
                        )
                    })
                    .collect::<Vec<_>>()
            })
        };
        assert_eq!(
            of("we didnt saw any errors", "we did not see any errors"),
            Some(vec!["-didnt saw".into(), "+did not see".into()])
        );
        assert_eq!(of("the same", "the same"), Some(vec![]));
        assert_eq!(of("one two three", "vier fünf sechs"), None);
        assert_eq!(changes("a b", "a b c").expect("a text").text, "a b c");
    }

    #[test]
    fn whitespace_and_size_limit() {
        let c = changes("  hello   world", "  hello brave world").expect("diff");
        assert!(c.added.iter().all(|m| m.from < m.to));
        assert_eq!(
            c.added
                .iter()
                .map(|m| &"  hello brave world"[m.from..m.to])
                .collect::<Vec<_>>(),
            vec!["brave"]
        );
        let huge = "word ".repeat(MOST + 1);
        assert!(changes(&huge, &huge).is_none());
    }
}
