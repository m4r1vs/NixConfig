//! An Obsidian note prepared for the shell's shared editorial Markdown renderer (`markdown-reformed`
//! with `ParseOptions::notes()`): frontmatter becomes `Preview.facts`, `%%` comments and a duplicate
//! title H1 are stripped, while callouts, highlights, tags, and wikilinks stay intact for native
//! rendering. Local images are strictly allowlisted inside the canonicalized vault root.
use super::prelude::*;
use std::{
    collections::{BTreeMap, HashMap},
    fs,
    path::{Component, Path, PathBuf},
    time::SystemTime,
};

pub struct Vault {
    pub root: PathBuf,
    /// Canonicalized `root`, cached once so note switches do not re-canonicalize on every select
    canon_root: Option<PathBuf>,
    /// Image files indexed by filename, as Obsidian shortest-path links reference them
    pub pictures: HashMap<String, PathBuf>,
}

/// Image extensions supported by `markdown-reformed`
pub fn is_image_ext(ext: &str) -> bool {
    matches!(
        ext.to_ascii_lowercase().as_str(),
        "png" | "jpg" | "jpeg" | "gif" | "webp" | "svg" | "avif" | "bmp" | "ico"
    )
}

fn has_image_ext(path: &str) -> bool {
    let trimmed = path.trim();
    let without_frag = trimmed.split('#').next().unwrap_or(trimmed);
    let without_query = without_frag.split('?').next().unwrap_or(without_frag);
    let file_name = without_query.rsplit(['/', '\\']).next().unwrap_or("");
    file_name
        .rsplit_once('.')
        .is_some_and(|(_, ext)| is_image_ext(ext))
}

/// `3 h ago`
pub fn ago(seconds: u64) -> String {
    let (count, unit) = match seconds {
        0..60 => return "just now".into(),
        60..3600 => (seconds / 60, "min"),
        3600..86400 => (seconds / 3600, "h"),
        86400..172_800 => return "yesterday".into(),
        172_800..5_184_000 => (seconds / 86400, "days"),
        5_184_000..63_072_000 => (seconds / 2_592_000, "months"),
        _ => (seconds / 31_536_000, "years"),
    };
    format!("{count} {unit} ago")
}

/// The frontmatter properties at the top, and the body after them. Only simple properties are kept.
pub fn properties(text: &str) -> (Vec<(String, String)>, &str) {
    let Some(rest) = text
        .strip_prefix("---\n")
        .or_else(|| text.strip_prefix("---\r\n"))
    else {
        return (vec![], text);
    };
    let mut offset = 0;
    let mut found = None;
    for line in rest.split_inclusive('\n') {
        if line.trim_end_matches(['\r', '\n']) == "---" {
            found = Some((&rest[..offset], &rest[offset + line.len()..]));
            break;
        }
        offset += line.len();
    }
    let Some((top, body)) = found else {
        return (vec![], text);
    };
    let mut all: Vec<(String, String)> = vec![];
    for line in top.lines() {
        let line = line.trim_end_matches('\r');
        if let Some(value) = line.trim_start().strip_prefix("- ") {
            if let Some((_, last)) = all.last_mut() {
                if !last.is_empty() {
                    last.push_str(", ");
                }
                last.push_str(value.trim().trim_matches(['"', '\'']));
            }
        } else if let Some((name, value)) = line
            .split_once(':')
            .filter(|(name, _)| !name.starts_with(' '))
        {
            all.push((
                name.trim().into(),
                value
                    .trim()
                    .trim_matches(['[', ']', '"', '\''])
                    .trim()
                    .into(),
            ));
        }
    }
    all.retain(|(name, value)| {
        !value.is_empty()
            && value.chars().count() < 60
            && !matches!(name.as_str(), "cssclass" | "cssclasses" | "aliases" | "id")
    });
    (all, body)
}

/// `[[a|b]]` is `b`, `[[folder/a]]` is `a`
fn name_of(link: &str) -> &str {
    link.split_once('|')
        .map_or_else(|| link.rsplit('/').next().unwrap_or(link), |(_, name)| name)
        .trim()
}

/// Strips `[[...]]` wikilink syntax into plain display labels (for single-line search excerpts only)
fn links_plain(line: &str) -> String {
    let (mut done, mut rest) = (String::new(), line);
    while let Some((before, after)) = rest.split_once("[[") {
        let Some((link, after)) = after.split_once("]]") else {
            break;
        };
        done += &format!(
            "{}[{}](note)",
            before.strip_suffix('!').unwrap_or(before),
            name_of(link)
        );
        rest = after;
    }
    done + rest
}

/// Without Markdown syntax, for a single-line search excerpt
pub fn plain(line: &str) -> String {
    let line = strip_inline_comments(line);
    let line = links_plain(&line);
    let mut line = line.trim_start_matches(['#', '>', ' ', '\t', '|']);
    for sign in ["- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "+ "] {
        if let Some(rest) = line.strip_prefix(sign) {
            line = rest;
            break;
        }
    }
    let mut text = line
        .replace("](note)", "\u{1}")
        .replace('*', "")
        .replace("==", "")
        .replace('`', "")
        .replace(" | ", ", ");
    while let Some(end) = text.find('\u{1}') {
        text.remove(end);
        if let Some(start) = text[..end].rfind('[') {
            text.remove(start);
        }
    }
    text.trim_end_matches(['|', ' ']).into()
}

fn strip_inline_comments(line: &str) -> String {
    if !line.contains("%%") {
        return line.into();
    }
    let mut out = String::with_capacity(line.len());
    let mut rest = line;
    let mut in_comment = false;
    while !rest.is_empty() {
        if in_comment {
            if let Some(end) = rest.find("%%") {
                rest = &rest[end + 2..];
                in_comment = false;
            } else {
                break;
            }
        } else if let Some(start) = rest.find("%%") {
            out.push_str(&rest[..start]);
            rest = &rest[start + 2..];
            in_comment = true;
        } else {
            out.push_str(rest);
            break;
        }
    }
    out
}

/// Parses the opening or closing marker of a fenced code block (```` ``` ```` or `~~~`)
fn fence_marker(line: &str) -> Option<(char, usize, &str)> {
    let trimmed = line.trim_start();
    let ch = trimmed.chars().next()?;
    if ch != '`' && ch != '~' {
        return None;
    }
    let count = trimmed.bytes().take_while(|&b| b == ch as u8).count();
    (count >= 3).then_some((ch, count, &trimmed[count..]))
}

fn step_fence(fence: &mut Option<(char, usize)>, line: &str) -> bool {
    if let Some((fch, flen)) = *fence {
        if let Some((ch, count, rest)) = fence_marker(line)
            && ch == fch
            && count >= flen
            && rest.trim().is_empty()
        {
            *fence = None;
        }
        return true;
    }
    if let Some((ch, count, rest)) = fence_marker(line)
        && (ch != '`' || !rest.contains('`'))
    {
        *fence = Some((ch, count));
        return true;
    }
    false
}

/// Finds the end byte offset (inclusive) of an inline backtick code span starting at `rest`
fn skip_backtick_span(rest: &str) -> usize {
    let run = rest.bytes().take_while(|&b| b == b'`').count();
    let after = &rest[run..];
    let ticks = &rest[..run];
    let mut search = 0;
    while let Some(idx) = after[search..].find(ticks) {
        let abs = search + idx;
        let before_ok = abs == 0 || after.as_bytes()[abs - 1] != b'`';
        let after_pos = abs + run;
        let after_ok = after_pos == after.len() || after.as_bytes()[after_pos] != b'`';
        if before_ok && after_ok {
            return run + after_pos;
        }
        search = abs + 1;
    }
    run
}

/// Strips `%%` Obsidian comments from a single non-code line, tracking multi-line comment state.
/// Returns `None` if the line was entirely consumed by comments and should be dropped.
fn strip_line_comments(line: &str, in_comment: &mut bool) -> Option<String> {
    if !*in_comment && !line.contains("%%") {
        return Some(line.into());
    }
    let had_content = !line.trim().is_empty();
    let mut out = String::with_capacity(line.len());
    let mut rest = line;
    while !rest.is_empty() {
        if *in_comment {
            if let Some(end) = rest.find("%%") {
                rest = &rest[end + 2..];
                *in_comment = false;
            } else {
                rest = "";
            }
            continue;
        }
        let Some(pos) = rest.find(['`', '%']) else {
            out.push_str(rest);
            break;
        };
        out.push_str(&rest[..pos]);
        rest = &rest[pos..];
        if rest.starts_with('`') {
            let end = skip_backtick_span(rest);
            out.push_str(&rest[..end]);
            rest = &rest[end..];
        } else if let Some(after) = rest.strip_prefix("%%") {
            *in_comment = true;
            rest = after;
        } else {
            out.push('%');
            rest = &rest[1..];
        }
    }
    if had_content && out.trim().is_empty() {
        None
    } else {
        Some(out)
    }
}

/// Parses a Markdown image `alt](dest "title")` after the leading `![`.
/// Returns `(destination, bytes_consumed)` past the closing `)`.
fn parse_md_image(after: &str) -> Option<(&str, usize)> {
    let bytes = after.as_bytes();
    let mut i = 0;
    let mut bracket_depth = 0usize;
    while i < bytes.len() {
        match bytes[i] {
            b'\\' if i + 1 < bytes.len() => i += 2,
            b'[' => {
                bracket_depth += 1;
                i += 1;
            }
            b']' => {
                if bracket_depth == 0 {
                    break;
                }
                bracket_depth -= 1;
                i += 1;
            }
            b'\n' | b'\r' => return None,
            _ => i += 1,
        }
    }
    if bytes.get(i) != Some(&b']') || bytes.get(i + 1) != Some(&b'(') {
        return None;
    }
    let mut j = i + 2;
    while j < bytes.len() && bytes[j].is_ascii_whitespace() {
        if bytes[j] == b'\n' || bytes[j] == b'\r' {
            return None;
        }
        j += 1;
    }
    if j >= bytes.len() {
        return None;
    }
    let (dest, mut k) = if bytes[j] == b'<' {
        let start = j + 1;
        let mut p = start;
        while p < bytes.len() && bytes[p] != b'>' {
            if bytes[p] == b'\n' || bytes[p] == b'\r' {
                return None;
            }
            p += 1;
        }
        if bytes.get(p) != Some(&b'>') {
            return None;
        }
        (&after[start..p], p + 1)
    } else {
        let start = j;
        let mut p = start;
        let mut paren_depth = 0usize;
        while p < bytes.len() {
            match bytes[p] {
                b'\\' if p + 1 < bytes.len() => p += 2,
                b'(' => {
                    paren_depth += 1;
                    p += 1;
                }
                b')' => {
                    if paren_depth == 0 {
                        break;
                    }
                    paren_depth -= 1;
                    p += 1;
                }
                b if b.is_ascii_whitespace() => break,
                _ => p += 1,
            }
        }
        (&after[start..p], p)
    };
    while k < bytes.len() && bytes[k] != b')' {
        if bytes[k] == b'\n' || bytes[k] == b'\r' {
            return None;
        }
        if bytes[k] == b'\\' && k + 1 < bytes.len() {
            k += 2;
        } else {
            k += 1;
        }
    }
    if bytes.get(k) != Some(&b')') {
        return None;
    }
    Some((dest.trim(), k + 1))
}

/// Extracts all image destinations referenced on a single non-code Markdown line:
/// `![[img.png]]`, `![[img.png|200]]`, and `![alt](rel/img.png)`.
fn extract_line_images(line: &str) -> Vec<&str> {
    let mut targets = vec![];
    let mut rest = line;
    while !rest.is_empty() {
        let Some(pos) = rest.find(['`', '\\', '!']) else {
            break;
        };
        rest = &rest[pos..];
        if rest.starts_with('`') {
            let end = skip_backtick_span(rest);
            rest = &rest[end..];
        } else if rest.starts_with('\\') && rest.len() > 1 {
            let ch = rest[1..].chars().next().map_or(1, char::len_utf8);
            rest = &rest[1 + ch..];
        } else if let Some(after) = rest.strip_prefix("![[") {
            if let Some(end) = after.find("]]") {
                let inner = &after[..end];
                if !inner.contains(['\n', '[', ']', '<', '>']) {
                    let target = inner.split_once('|').map_or(inner, |(t, _)| t).trim();
                    if !target.is_empty() {
                        targets.push(target);
                    }
                    rest = &after[end + 2..];
                    continue;
                }
            }
            rest = &rest[1..];
        } else if let Some(after) = rest.strip_prefix("![") {
            if let Some((dest, consumed)) = parse_md_image(after) {
                if !dest.is_empty() {
                    targets.push(dest);
                }
                rest = &after[consumed..];
                continue;
            }
            rest = &rest[1..];
        } else {
            rest = &rest[1..];
        }
    }
    targets
}

/// If the entire trimmed line is a single image reference, returns its destination key.
fn standalone_image_target(line: &str) -> Option<&str> {
    let trimmed = line.trim();
    if let Some(after) = trimmed.strip_prefix("![[") {
        let end = after.find("]]")?;
        if end + 2 != after.len() {
            return None;
        }
        let inner = &after[..end];
        if inner.contains(['\n', '[', ']', '<', '>']) {
            return None;
        }
        let target = inner.split_once('|').map_or(inner, |(t, _)| t).trim();
        return (!target.is_empty()).then_some(target);
    }
    if let Some(after) = trimmed.strip_prefix("![") {
        let (dest, consumed) = parse_md_image(after)?;
        if consumed == after.len() && !dest.is_empty() {
            return Some(dest);
        }
    }
    None
}

fn percent_decode(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let hex = |b: u8| match b {
                b'0'..=b'9' => Some(b - b'0'),
                b'a'..=b'f' => Some(b - b'a' + 10),
                b'A'..=b'F' => Some(b - b'A' + 10),
                _ => None,
            };
            if let (Some(hi), Some(lo)) = (hex(bytes[i + 1]), hex(bytes[i + 2])) {
                out.push((hi << 4) | lo);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn has_uri_scheme(s: &str) -> bool {
    let mut chars = s.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    if !first.is_ascii_alphabetic() {
        return false;
    }
    for c in chars {
        if c == ':' {
            return true;
        }
        if !(c.is_ascii_alphanumeric() || matches!(c, '+' | '-' | '.')) {
            return false;
        }
    }
    false
}

/// Rejects absolute paths, URI schemes, backslashes, NUL bytes, and any `..` traversal component.
fn is_safe_rel_path(p: &str) -> bool {
    if p.is_empty()
        || p.starts_with('/')
        || p.starts_with('\\')
        || p.contains('\\')
        || p.contains('\0')
        || has_uri_scheme(p)
    {
        return false;
    }
    let path = Path::new(p);
    !path.is_absolute()
        && path
            .components()
            .all(|c| matches!(c, Component::Normal(_) | Component::CurDir))
}

impl Vault {
    /// Creates a `Vault` and caches the canonicalized root once for allowlist image resolution.
    pub fn new(root: PathBuf, pictures: HashMap<String, PathBuf>) -> Self {
        let canon_root = fs::canonicalize(&root).ok();
        Self {
            root,
            canon_root,
            pictures,
        }
    }

    /// Resolves a local image target strictly inside the canonicalized vault root.
    /// Rejects absolute paths, URI schemes, `..` traversals, non-image extensions, and any symlink
    /// whose canonical target escapes the vault root.
    fn resolve_image(&self, canon_vault: &Path, folder: &str, raw_target: &str) -> Option<PathBuf> {
        let stripped = raw_target
            .trim()
            .split('#')
            .next()
            .unwrap_or("")
            .split('?')
            .next()
            .unwrap_or("")
            .trim();
        if !is_safe_rel_path(stripped) {
            return None;
        }
        let decoded = percent_decode(stripped);
        if !is_safe_rel_path(&decoded) || !has_image_ext(&decoded) {
            return None;
        }

        let check = |cand: &Path| -> Option<PathBuf> {
            let canon_img = fs::canonicalize(cand).ok()?;
            (canon_img.starts_with(canon_vault) && canon_img.is_file()).then_some(canon_img)
        };

        if !folder.is_empty()
            && let Some(found) = check(&canon_vault.join(folder).join(&decoded))
        {
            return Some(found);
        }
        if let Some(found) = check(&canon_vault.join(&decoded)) {
            return Some(found);
        }
        let bare = decoded.trim_start_matches("./");
        if !bare.contains('/')
            && let Some(path) = self.pictures.get(bare)
            && let Some(found) = check(path)
        {
            return Some(found);
        }
        None
    }

    /// Prepares the Markdown body (preserving callouts, highlights, tags, wikilinks, and image
    /// references) and returns the strictly allowlisted local `images` map for `Preview.images`.
    fn prepare(&self, folder: &str, name: &str, text: &str) -> (String, BTreeMap<String, PathBuf>) {
        let canon_vault = self.canon_root.as_deref();
        let mut images = BTreeMap::new();
        let mut cleaned = Vec::new();
        let mut fence = None;
        let mut comment = false;
        let mut seen_content = false;

        for raw_line in text.lines() {
            let line = raw_line.trim_end_matches('\r');
            if step_fence(&mut fence, line) {
                seen_content = true;
                cleaned.push((line.to_string(), false));
                continue;
            }
            let Some(line) = strip_line_comments(line, &mut comment) else {
                continue;
            };
            if !seen_content {
                if line.trim().is_empty() {
                    continue;
                }
                if let Some(title) = line.strip_prefix("# ")
                    && title.trim().to_lowercase() == name.to_lowercase()
                {
                    seen_content = true;
                    continue;
                }
                seen_content = true;
            }
            if let Some(cv) = canon_vault {
                for target in extract_line_images(&line) {
                    if !images.contains_key(target)
                        && let Some(canon_img) = self.resolve_image(cv, folder, target)
                    {
                        images.insert(target.to_string(), canon_img);
                    }
                }
            }
            let is_standalone_allowed_img =
                standalone_image_target(&line).is_some_and(|target| images.contains_key(target));
            cleaned.push((line, is_standalone_allowed_img));
        }

        // Ensure standalone allowed images form their own paragraph so `markdown.rs` renders them
        // as image blocks rather than inline chips when adjacent to prose lines without blank lines.
        let mut out = String::new();
        let mut need_blank_before_next = false;
        for (line, is_img) in cleaned {
            if is_img {
                if !out.is_empty() && !out.ends_with("\n\n") {
                    out.push('\n');
                }
                out.push_str(&line);
                out.push('\n');
                need_blank_before_next = true;
                continue;
            }
            if need_blank_before_next {
                if !line.trim().is_empty() {
                    out.push('\n');
                }
                need_blank_before_next = false;
            }
            out.push_str(&line);
            out.push('\n');
        }
        (out, images)
    }

    /// Prepares a note preview using cached `text` and `edited` metadata when already in RAM,
    /// falling back to disk reads/stat only when omitted.
    pub fn preview_with_text(
        &self,
        note: &str,
        find: Vec<String>,
        text: Option<&str>,
        edited: Option<SystemTime>,
    ) -> Preview {
        let file = self.root.join(format!("{note}.md"));
        let (folder, name) = note.rsplit_once('/').unwrap_or(("", note));
        let edited = edited
            .or_else(|| fs::metadata(&file).and_then(|about| about.modified()).ok())
            .map(|at| {
                format!(
                    "Edited {}",
                    ago(SystemTime::now()
                        .duration_since(at)
                        .unwrap_or_default()
                        .as_secs())
                )
            });
        let caption = [
            Some(folder.replace('/', " / ")).filter(|f| !f.is_empty()),
            edited,
        ]
        .into_iter()
        .flatten()
        .collect::<Vec<_>>()
        .join("  ·  ");
        let base = Preview {
            id: note.into(),
            caption: Some(caption).filter(|c| !c.is_empty()),
            title: Some(name.into()),
            markdown: true,
            ..Default::default()
        };
        let owned;
        let text = match text {
            Some(text) => text,
            None => match fs::read_to_string(&file) {
                Ok(loaded) => {
                    owned = loaded;
                    &owned
                }
                Err(_) => {
                    return Preview {
                        text: Some("This note cannot be read".into()),
                        ..base
                    };
                }
            },
        };
        let (props, rest) = properties(text);
        let (body, images) = self.prepare(folder, name, rest);
        let mut facts: Vec<Fact> = props
            .into_iter()
            .take(5)
            .map(|(name, value)| {
                if name == "tags" {
                    Fact {
                        value: value
                            .split([',', ' '])
                            .map(str::trim)
                            .filter(|tag| !tag.is_empty())
                            .map(|tag| format!("#{}", tag.trim_start_matches('#')))
                            .collect::<Vec<_>>()
                            .join(" "),
                        ..Default::default()
                    }
                } else {
                    Fact {
                        label: Some(name),
                        value,
                        ..Default::default()
                    }
                }
            })
            .collect();
        let (open, done) = count_tasks(&body);
        if open + done > 0 {
            facts.push(Fact {
                icon: Icon::name("checked"),
                value: format!("{done} of {} done", open + done),
                ..Default::default()
            });
        }
        Preview {
            facts,
            text: Some(body),
            find,
            images,
            ..base
        }
    }

    pub fn preview(&self, note: &str, find: Vec<String>) -> Preview {
        self.preview_with_text(note, find, None, None)
    }
}

fn count_tasks(body: &str) -> (usize, usize) {
    let (mut open, mut done, mut fence) = (0, 0, None);
    for line in body.lines() {
        if step_fence(&mut fence, line) {
            continue;
        }
        let s = line.trim_start();
        if s.starts_with("- [ ]") {
            open += 1;
        } else if s.starts_with("- [x]") || s.starts_with("- [X]") {
            done += 1;
        }
    }
    (open, done)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::common::test::fakes;
    use std::os::unix::fs::symlink;

    #[test]
    fn properties_of_a_note() {
        let (all, rest) = properties("---\ntags: [a, b]\nempty:\nlist:\n  - x\n  - y\n---\n# T\n");
        assert_eq!(
            all,
            [
                ("tags".into(), "a, b".into()),
                ("list".into(), "x, y".into())
            ]
        );
        assert_eq!(rest, "# T\n");
        assert_eq!(properties("---\nno end"), (vec![], "---\nno end"));
    }

    #[test]
    fn preserves_obsidian_syntax_and_strips_comments_and_duplicate_h1() {
        let fakes = fakes();
        let root = fakes.dir().join("vault");
        fs::create_dir_all(root.join("assets")).unwrap();
        fs::write(root.join("assets/a.png"), b"png").unwrap();
        let vault = Vault::new(
            root.clone(),
            HashMap::from([("a.png".into(), root.join("assets/a.png"))]),
        );
        let input = "\
# Note
See [[x/Y]] and [[Z|the z]] with ==highlight== and #garden/spring
> [!NOTE] Keep callout
> body
![[a.png|200]]
![[b.png]]
%% single line comment %%
Inline %% secret %% visible
%%
multiline
hidden
%%
```md
%% keep in code %%
[[d]]
```";
        let (md, images) = vault.prepare("", "Note", input);
        assert!(md.contains("[[x/Y]]") && md.contains("[[Z|the z]]"), "{md}");
        assert!(md.contains("==highlight=="), "{md}");
        assert!(md.contains("#garden/spring"), "{md}");
        assert!(md.contains("> [!NOTE] Keep callout"), "{md}");
        assert!(md.contains("![[a.png|200]]"), "{md}");
        assert!(md.contains("%% keep in code %%"), "{md}");
        assert!(!md.contains("# Note"), "{md}");
        assert!(!md.contains("single line comment"), "{md}");
        assert!(!md.contains("secret"), "{md}");
        assert!(!md.contains("multiline"), "{md}");
        assert!(md.contains("Inline  visible"), "{md}");
        assert_eq!(
            images.get("a.png"),
            Some(&fs::canonicalize(root.join("assets/a.png")).unwrap())
        );
        assert!(!images.contains_key("b.png"));
        assert_eq!(plain("- [ ] **a** [[b/C]] `d` ==e=="), "a C d e");
    }

    #[test]
    fn image_allowlist_blocks_symlink_escape_traversal_and_absolute_paths() {
        let fakes = fakes();
        let root = fakes.dir().join("vault");
        let outside = fakes.dir().join("outside");
        fs::create_dir_all(root.join("sub")).unwrap();
        fs::create_dir_all(root.join("assets")).unwrap();
        fs::create_dir_all(&outside).unwrap();

        // Legitimate images inside the vault
        fs::write(root.join("sub/local.png"), b"png").unwrap();
        fs::write(root.join("assets/pic with space.jpg"), b"jpg").unwrap();
        symlink(
            root.join("assets/pic with space.jpg"),
            root.join("sub/in_vault_link.jpg"),
        )
        .unwrap();

        // Secret image outside the vault + symlink escapes pointing to it
        let secret = outside.join("secret.png");
        fs::write(&secret, b"secret").unwrap();
        symlink(&secret, root.join("sub/escape_file.png")).unwrap();
        symlink(&outside, root.join("sub/escape_dir")).unwrap();
        // Directory disguised with .png extension
        fs::create_dir_all(root.join("sub/dir.png")).unwrap();

        let note = format!(
            "\
![[local.png]]
![[pic with space.jpg|200]]
![ok](in_vault_link.jpg)
![ok2](./local.png)
![escape-sym](escape_file.png)
![[escape_file.png]]
![escape-dir](escape_dir/secret.png)
![[escape_dir/secret.png]]
![dotdot](../outside/secret.png)
![dotdot2](../../outside/secret.png)
![dotdot-enc](%2e%2e/outside/secret.png)
![[../outside/secret.png]]
![abs]({})
![abs-etc](/etc/passwd.png)
![file-uri](file://{}/secret.png)
![remote](https://example.org/x.png)
![dir](dir.png)
```md
![[local.png]]
```",
            secret.display(),
            outside.display(),
        );
        fs::write(root.join("sub/Test.md"), &note).unwrap();

        let vault = Vault::new(
            root.clone(),
            HashMap::from([
                (
                    "pic with space.jpg".into(),
                    root.join("assets/pic with space.jpg"),
                ),
                // Even if an escaping symlink is in `pictures`, it must still be rejected
                ("escape_file.png".into(), root.join("sub/escape_file.png")),
            ]),
        );

        let preview = vault.preview("sub/Test", vec![]);
        let canon_vault = fs::canonicalize(&root).unwrap();

        // Allowed in-vault images ARE present
        assert_eq!(
            preview.images.get("local.png"),
            Some(&fs::canonicalize(root.join("sub/local.png")).unwrap())
        );
        assert_eq!(
            preview.images.get("./local.png"),
            Some(&fs::canonicalize(root.join("sub/local.png")).unwrap())
        );
        assert_eq!(
            preview.images.get("pic with space.jpg"),
            Some(&fs::canonicalize(root.join("assets/pic with space.jpg")).unwrap())
        );
        assert_eq!(
            preview.images.get("in_vault_link.jpg"),
            Some(&fs::canonicalize(root.join("assets/pic with space.jpg")).unwrap())
        );

        // Escapes, traversals, absolute paths, URIs, and directories are NEVER added
        assert_eq!(preview.images.len(), 4, "{:?}", preview.images);
        for (key, path) in &preview.images {
            assert!(
                path.starts_with(&canon_vault) && path.is_file(),
                "unexpected image allowed: {key} -> {}",
                path.display()
            );
        }
    }

    #[test]
    fn cached_text_preview_matches_disk_preview_and_skips_disk_read() {
        let fakes = fakes();
        let root = fakes.dir().join("vault");
        fs::create_dir_all(root.join("Work")).unwrap();
        fs::create_dir_all(root.join("assets")).unwrap();
        fs::write(root.join("assets/chart.png"), b"png").unwrap();

        let raw = "\
---
tags: [rust, perf]
status: active
---
# Plan
- [x] cache canon_root
- [ ] coalesce previews
See ==fast path== and ![[chart.png]]
%% hidden %%";
        let note_file = root.join("Work/Plan.md");
        fs::write(&note_file, raw).unwrap();
        let edited = SystemTime::now() - Duration::from_secs(7200);
        fs::File::options()
            .write(true)
            .open(&note_file)
            .unwrap()
            .set_modified(edited)
            .unwrap();
        let mtime = fs::metadata(&note_file).unwrap().modified().unwrap();

        let vault = Vault::new(
            root.clone(),
            HashMap::from([("chart.png".into(), root.join("assets/chart.png"))]),
        );
        assert_eq!(vault.canon_root, fs::canonicalize(&root).ok());

        let from_disk = vault.preview("Work/Plan", vec!["fast".into()]);
        let from_ram =
            vault.preview_with_text("Work/Plan", vec!["fast".into()], Some(raw), Some(mtime));
        assert_eq!(from_ram, from_disk);

        // Removing the markdown file proves `preview_with_text` does not touch disk for text/mtime
        fs::remove_file(&note_file).unwrap();
        let from_ram_without_file =
            vault.preview_with_text("Work/Plan", vec!["fast".into()], Some(raw), Some(mtime));
        assert_eq!(from_ram_without_file, from_disk);
    }

    #[test]
    fn how_long_ago() {
        assert_eq!(
            [5, 120, 7200, 90_000, 400_000, 8_000_000, 70_000_000].map(ago),
            [
                "just now",
                "2 min ago",
                "2 h ago",
                "yesterday",
                "4 days ago",
                "3 months ago",
                "2 years ago"
            ]
        );
    }
}
