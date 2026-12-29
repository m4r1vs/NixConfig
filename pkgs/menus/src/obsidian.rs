//! Notes of the Obsidian vault, by their name or their folder
use crate::common::{notify, prelude::*};
use std::{env, fs, io, path::{Path, PathBuf}};

#[derive(Deserialize)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
    pub vault: PathBuf,
    /// As Obsidian knows it
    pub name: String,
}

const NOTES: u64 = 0;
const OPEN: u64 = 1;
const SLOW: u64 = 2;

/// All notes by their path in the vault, without `.md`. Nothing in hidden folders, and links to folders are not followed
fn notes(vault: &Path) -> io::Result<Vec<String>> {
    let (mut found, mut folders) = (vec![], vec![(fs::read_dir(vault)?, String::new())]);
    while let Some((folder, path)) = folders.pop() {
        for entry in folder.flatten() {
            // Another encoding cannot be told to Obsidian
            let Some(name) = entry.file_name().to_str().filter(|name| !name.starts_with('.')).map(String::from) else { continue };
            let Ok(kind) = entry.file_type() else { continue };
            if kind.is_dir() {
                // One that must not be read is left out
                if let Ok(folder) = fs::read_dir(entry.path()) { folders.push((folder, format!("{path}{name}/"))) }
            } else if let Some(note) = name.strip_suffix(".md") && (kind.is_file() || entry.path().is_file()) {
                found.push(format!("{path}{note}"));
            }
        }
    }
    found.sort_by_cached_key(|path| order(path));
    Ok(found)
}

/// Close to the order of `sort` in a language with accents: Ä is an A, and small and large letters are the same
fn order(path: &str) -> (String, String) {
    let base = |c: char| match c {
        'à'..='å' => 'a', 'ç' => 'c', 'è'..='ë' => 'e', 'ì'..='ï' => 'i', 'ñ' => 'n', 'ò'..='ö' | 'ø' => 'o', 'ù'..='ü' => 'u', 'ý' | 'ÿ' => 'y', 'ß' => 's', c => c,
    };
    (path.to_lowercase().chars().map(base).collect(), path.into())
}

fn row(path: String) -> Row {
    let (folder, name) = path.rsplit_once('/').unwrap_or(("", &path));
    Row { subtitle: Some(folder.replace('/', " / ")).filter(|folder| !folder.is_empty()), keywords: Some(path.clone()), ..Row::new(path.clone(), name) }
}

/// As a part of an address. `/` stays, as Obsidian takes it for folders
fn encoded(text: &str) -> String {
    text.bytes().map(|byte| match byte {
        b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' | b'/' => char::from(byte).to_string(),
        _ => format!("%{byte:02X}"),
    }).collect()
}

/// As people write it
fn short(path: &Path) -> String {
    match env::home_dir().and_then(|home| path.strip_prefix(home).ok().map(Path::to_path_buf)) { Some(rest) => format!("~/{}", rest.display()), None => path.display().to_string() }
}

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let view = |busy| View {
        id: "main".into(), accent: Accent::Secondary, search: Search::Title, placeholder: Some("Open Obsidian Note…".into()), icon: Icon::name("obsidian"), busy,
        empty: Some("There are no notes in this vault".into()),
        // Only to say it. An empty page is one without any rows, not one where none matches
        other: Some(Other::new("none", "No note with this name", When::Nomatch)), ..Default::default()
    };
    // The window waits 40 ms for its first rows, and reading them is mostly faster. It is only busy if not
    shell.view(view(false));
    job(&shell.events(), SLOW, || std::thread::sleep(Duration::from_millis(30)));
    let vault = settings.vault.clone();
    job(&shell.events(), NOTES, move || notes(&vault));

    let (mut reading, mut chosen) = (true, None::<String>);
    let mut opening = None;
    for event in &events {
        match event {
            Event::Done(SLOW, _) if reading => { shell.view(view(true)); }
            Event::Done(NOTES, found) => {
                reading = false;
                match take::<io::Result<Vec<String>>>(found) {
                    Ok(notes) => { shell.rows(notes.into_iter().map(row).collect()); shell.done(); }
                    Err(error) if error.kind() == io::ErrorKind::NotFound => { shell.error(format!("Vault not found: {}", short(&settings.vault))); }
                    Err(error) => { shell.error(format!("Could not read {}: {error}", short(&settings.vault))); }
                }
            }
            Event::Shell(FromShell::Pick(pick)) if chosen.is_none() && !pick.id.is_empty() => { chosen = Some(pick.id); shell.close(); }
            // Only now, so that Obsidian can have the focus
            Event::Shell(FromShell::Closed(_)) => {
                let Some(note) = chosen.take() else { return };
                let (common, url) = (settings.common.clone(), format!("obsidian://open?vault={}&file={}", encoded(&settings.name).replace('/', "%2F"), encoded(&note)));
                opening = Some(note);
                job(&shell.events(), OPEN, move || common.open(&url));
            }
            Event::Done(OPEN, opened) => {
                let note = opening.as_deref().unwrap_or_default();
                notify::send(&settings.common, match take::<Result<(), RunError>>(opened) {
                    Ok(()) => Notice { title: "Opened in Obsidian:", body: note, urgency: Urgency::Low, icon: "nix-mascot-with-notebook", tag: "obsidian", ms: 1200, transient: true },
                    Err(_) => Notice { title: "Could not open the note:", body: note, urgency: Urgency::Critical, icon: "nix-mascot-confused", tag: "obsidian", ..Default::default() },
                });
                return;
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses() {
        assert_eq!(encoded("Work/Über & #1 100%? it's.md-_~"), "Work/%C3%9Cber%20%26%20%231%20100%25%3F%20it%27s.md-_~");
    }

    #[test]
    fn rows_of_notes() {
        let deep = row("Work/Ideas/A, B".into());
        assert_eq!((deep.id.as_str(), deep.title.as_str(), deep.subtitle.as_deref(), deep.keywords.as_deref()), ("Work/Ideas/A, B", "A, B", Some("Work / Ideas"), Some("Work/Ideas/A, B")));
        let top = row("Inbox".into());
        assert_eq!((top.title.as_str(), top.subtitle), ("Inbox", None));
    }

    #[test]
    fn accents_and_capitals_do_not_count() {
        let mut paths = ["Zebra", "Übung", "apple", "Vase", "Apfel", "Tee/b", "Tee/A"];
        paths.sort_by_key(|path| order(path));
        assert_eq!(paths, ["Apfel", "apple", "Tee/A", "Tee/b", "Übung", "Vase", "Zebra"]);
    }
}
