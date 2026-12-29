//! The clipboard
use super::{run::{self, RunError}, settings::Common};
use std::time::Duration;

pub fn copy(common: &Common, text: &str) -> Result<(), RunError> {
    run::run(&common.copy, Some(text.as_bytes()), Duration::from_secs(2)).map(drop)
}

/// The text in the clipboard, `None` if there is none. Whoever owns it may never answer, so it belongs into a
/// `job`, and there is a short limit
pub fn paste_text(common: &Common) -> Option<String> {
    let text = run::run(&run::argv(&common.clipboard, ["--type", "text"]), None, Duration::from_millis(800)).ok()?.stdout;
    Some(text).filter(|text| !text.trim().is_empty())
}

/// Pastes the clipboard into the window below. Only after `Closed`, before that the menu has the focus
pub fn paste(common: &Common) -> Result<(), RunError> { run::detached(&common.paste) }

#[cfg(test)]
mod tests {
    use super::*;
    use crate::common::test::{Answer, fakes};

    #[test]
    fn copies_and_reads() {
        let fakes = fakes();
        let common: Common = fakes.settings(serde_json::json!({}));
        copy(&common, "ä\nb").unwrap();
        assert_eq!(fakes.calls("copy")[0].input, "ä\nb");
        fakes.answer("clipboard", "--type text", "Grüße ");
        assert_eq!(paste_text(&common).as_deref(), Some("Grüße "));
        fakes.answer("clipboard", "--type text", Answer { code: 1, err: "Nothing is copied".into(), ..Default::default() });
        assert_eq!(paste_text(&common), None);
        fakes.answer("clipboard", "--type text", Answer { out: "late".into(), wait: 5.0, ..Default::default() });
        assert_eq!(paste_text(&common), None);
        paste(&common).unwrap();
        fakes.wait("paste", 1);
    }
}
