//! Notes of the Obsidian vault: today's journal pinned first, other journal entries hidden until
//! searched, last edited first otherwise, searchable by name/folder and inside their text, with
//! an editorial Markdown preview beside the list.
use crate::common::{
    note::{self, Vault},
    notify,
    prelude::*,
    text, time,
};
use std::{
    collections::HashMap,
    fs, io,
    path::{Path, PathBuf},
    sync::{
        Arc, Condvar, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    thread::JoinHandle,
    time::SystemTime,
};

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
const TEXTS: u64 = 3;
/// Rows for a query. Nobody looks further, and they are sent for each key
const MOST: usize = 200;
/// Daily journal folder in the vault (`Journal/YYYY-MM-DD`)
const JOURNAL_PREFIX: &str = "Journal/";

fn journal_entry(date: &str) -> String {
    format!("{JOURNAL_PREFIX}{date}")
}

fn is_journal(path: &str) -> bool {
    path.starts_with(JOURNAL_PREFIX)
}

/// Matching notes for a query, and how many matched by name/path.
/// On an empty query, today's journal entry is pinned first (if present) and all other `Journal/`
/// entries are excluded; any non-empty query searches the entire vault including journal entries.
fn match_notes<'a>(
    all: &'a [(String, Option<SystemTime>)],
    today_journal: &str,
    texts: Option<&Texts>,
    text: &str,
) -> (Vec<&'a String>, usize) {
    let words = Notes::words(text);
    if words.is_empty() {
        let mut found = Vec::with_capacity(all.len());
        if let Some((today, _)) = all.iter().find(|(path, _)| path == today_journal) {
            found.push(today);
        }
        found.extend(
            all.iter()
                .map(|(path, _)| path)
                .filter(|path| !is_journal(path)),
        );
        let count = found.len();
        return (found, count);
    }
    let mut found: Vec<_> = all
        .iter()
        .filter_map(|(path, _)| Some((rank(path, &words)?, path)))
        .collect();
    found.sort_by_key(|(rank, _)| *rank);
    let mut found: Vec<_> = found.into_iter().map(|(_, path)| path).take(MOST).collect();
    let named = found.len();
    // Two letters are in every note
    if let Some(texts) = texts.filter(|_| text.trim().chars().count() > 2) {
        let whole = words.join(" ");
        let mut inside: Vec<_> = all
            .iter()
            .map(|(path, _)| path)
            .filter(|path| {
                texts.get(*path).is_some_and(|(_, lower)| {
                    words.iter().all(|word| lower.contains(word.as_str()))
                        && rank(path, &words).is_none()
                })
            })
            .collect();
        // The words as they were typed first
        inside.sort_by_key(|path| !texts[*path].1.contains(&whole));
        found.extend(inside.into_iter().take(MOST - named));
    }
    (found, named)
}

/// All notes by their path in the vault, without `.md`, and in-vault pictures by filename.
/// Nothing in hidden folders, and symlinked folders are not followed.
fn notes(vault: &Path) -> io::Result<(Vec<String>, HashMap<String, PathBuf>)> {
    let canon_vault = fs::canonicalize(vault).ok();
    let mut pictures = HashMap::new();
    let (mut found, mut folders) = (vec![], vec![(fs::read_dir(vault)?, String::new())]);
    while let Some((folder, path)) = folders.pop() {
        for entry in folder.flatten() {
            // Another encoding cannot be told to Obsidian
            let Some(name) = entry
                .file_name()
                .to_str()
                .filter(|name| !name.starts_with('.'))
                .map(String::from)
            else {
                continue;
            };
            let Ok(kind) = entry.file_type() else {
                continue;
            };
            if kind.is_dir() {
                // One that must not be read is left out
                if let Ok(folder) = fs::read_dir(entry.path()) {
                    folders.push((folder, format!("{path}{name}/")));
                }
            } else if let Some(note) = name.strip_suffix(".md")
                && (kind.is_file() || entry.path().is_file())
            {
                found.push(format!("{path}{note}"));
            } else if name
                .rsplit_once('.')
                .is_some_and(|(_, ext)| note::is_image_ext(ext))
            {
                let file_path = entry.path();
                let allowed = if kind.is_file() {
                    true
                } else {
                    canon_vault.as_deref().is_some_and(|cv| {
                        fs::canonicalize(&file_path)
                            .is_ok_and(|canon| canon.starts_with(cv) && canon.is_file())
                    })
                };
                if allowed {
                    pictures.insert(name, file_path);
                }
            }
        }
    }
    found.sort_by_cached_key(|path| order(path));
    Ok((found, pictures))
}

fn edited(vault: &Path, note: &str) -> Option<SystemTime> {
    fs::metadata(vault.join(format!("{note}.md")))
        .ok()?
        .modified()
        .ok()
}

/// Days without a calendar, so no list changes at midnight
fn age(edited: Option<SystemTime>, now: SystemTime) -> &'static str {
    match edited.map(|at| now.duration_since(at).unwrap_or_default().as_secs() / 86400) {
        Some(0) => "Last 24 Hours",
        Some(1..7) => "Last 7 Days",
        Some(7..30) => "Last 30 Days",
        _ => "Earlier",
    }
}

/// How well a note fits by its name and folder, less is better: the whole name, the start of it,
/// the start of a word, the rest, the folder. `None` if a word is nowhere.
fn rank(path: &str, words: &[String]) -> Option<usize> {
    let path = path.to_lowercase();
    let name = path.rsplit('/').next().unwrap_or_default();
    if name == words.join(" ") {
        return Some(0);
    }
    words
        .iter()
        .map(|word| match name.find(word.as_str()) {
            Some(0) => Some(1),
            Some(at) if !name[..at].ends_with(char::is_alphanumeric) => Some(2),
            Some(_) => Some(3),
            None => path.contains(word.as_str()).then_some(5),
        })
        .sum::<Option<usize>>()
        .map(|sum| sum * 100 + name.chars().count().min(99))
}

/// The texts of all notes, and the same in lower case to search in
type Texts = HashMap<String, (String, String)>;
fn texts(vault: &Path, notes: &[String]) -> Texts {
    notes
        .iter()
        .filter_map(|note| {
            let text = fs::read_to_string(vault.join(format!("{note}.md"))).ok()?;
            let lower = text.to_lowercase();
            Some((note.clone(), (text, lower)))
        })
        .collect()
}

/// The line with the most of the words, around the first of them there
fn excerpt(text: &str, words: &[String]) -> Option<String> {
    let body = note::strip_frontmatter(text);
    let pick = |source: &str| {
        let mut best: Option<(usize, usize, String)> = None;
        for line in source.lines() {
            let line = note::plain(line);
            let lower = line.to_lowercase();
            let places: Vec<usize> = words
                .iter()
                .filter_map(|word| lower.find(word.as_str()))
                .collect();
            if places.len() > best.as_ref().map_or(0, |(count, ..)| *count) {
                best = Some((places.len(), *places.iter().min()?, line));
            }
        }
        let (_, at, line) = best?;
        let at = at.min(line.len());
        let start = line
            .char_indices()
            .map(|(n, _)| n)
            .filter(|n| *n <= at && (*n == 0 || line[..*n].ends_with(' ')) && at - n <= 24)
            .min()
            .unwrap_or(0);
        Some(format!(
            "{}{}",
            if start > 0 { "…" } else { "" },
            &line[start..]
        ))
    };
    pick(body).or_else(|| (body.len() != text.len()).then(|| pick(text)).flatten())
}

/// Close to the order of `sort` in a language with accents: Ä is an A, and small and large letters are the same
fn order(path: &str) -> (String, String) {
    let base = |c: char| match c {
        'à'..='å' => 'a',
        'ç' => 'c',
        'è'..='ë' => 'e',
        'ì'..='ï' => 'i',
        'ñ' => 'n',
        'ò'..='ö' | 'ø' => 'o',
        'ù'..='ü' => 'u',
        'ý' | 'ÿ' => 'y',
        'ß' => 's',
        c => c,
    };
    (path.to_lowercase().chars().map(base).collect(), path.into())
}

fn row(path: String) -> Row {
    let (folder, name) = path.rsplit_once('/').unwrap_or(("", &path));
    Row {
        subtitle: Some(folder.replace('/', " / ")).filter(|folder| !folder.is_empty()),
        keywords: Some(path.clone()),
        ..Row::new(path.clone(), name)
    }
}

/// As a part of an address. `/` stays, as Obsidian takes it for folders
fn encoded(text: &str) -> String {
    text.bytes()
        .map(|byte| match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' | b'/' => {
                char::from(byte).to_string()
            }
            _ => format!("%{byte:02X}"),
        })
        .collect()
}

struct PreviewRequest {
    note: String,
    find: Vec<String>,
    vault: Arc<Vault>,
    texts: Option<Arc<Texts>>,
    edited: Option<SystemTime>,
}

struct PreviewSlot<T> {
    next: Option<(u64, T)>,
    ended: bool,
}

/// Persistent single-thread preview worker that coalesces rapid selection changes and drops stale
/// generations both before starting work and before delivering the rendered preview.
struct PreviewWorker<T> {
    generation: Arc<AtomicU64>,
    slot: Arc<(Mutex<PreviewSlot<T>>, Condvar)>,
    worker: Option<JoinHandle<()>>,
}

impl<T: Send + 'static> PreviewWorker<T> {
    fn new<R>(
        mut render: impl FnMut(T) -> R + Send + 'static,
        mut deliver: impl FnMut(R) + Send + 'static,
    ) -> Self {
        let generation = Arc::new(AtomicU64::new(0));
        let slot = Arc::new((
            Mutex::new(PreviewSlot {
                next: None,
                ended: false,
            }),
            Condvar::new(),
        ));
        let (worker_gen, shared) = (generation.clone(), slot.clone());
        let worker = std::thread::spawn(move || {
            loop {
                let mut guard = shared.0.lock().unwrap_or_else(|e| e.into_inner());
                while guard.next.is_none() && !guard.ended {
                    guard = shared.1.wait(guard).unwrap_or_else(|e| e.into_inner());
                }
                let Some((expected, job)) = guard.next.take() else {
                    break;
                };
                drop(guard);
                if worker_gen.load(Ordering::Acquire) != expected {
                    continue;
                }
                let rendered = render(job);
                if worker_gen.load(Ordering::Acquire) != expected {
                    continue;
                }
                deliver(rendered);
            }
        });
        Self {
            generation,
            slot,
            worker: Some(worker),
        }
    }

    fn request(&self, job: T) -> u64 {
        let expected = self.generation.fetch_add(1, Ordering::AcqRel) + 1;
        {
            let mut guard = self.slot.0.lock().unwrap_or_else(|e| e.into_inner());
            guard.next = Some((expected, job));
        }
        self.slot.1.notify_one();
        expected
    }

    /// Cancels any pending or in-flight preview so closing the window skips stale deliveries.
    fn cancel(&self) {
        self.generation.fetch_add(1, Ordering::AcqRel);
        let mut guard = self.slot.0.lock().unwrap_or_else(|e| e.into_inner());
        guard.next = None;
    }
}

impl<T> Drop for PreviewWorker<T> {
    fn drop(&mut self) {
        {
            let mut guard = self.slot.0.lock().unwrap_or_else(|e| e.into_inner());
            guard.ended = true;
        }
        self.slot.1.notify_one();
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

struct Notes {
    shell: Shell,
    vault: Arc<Vault>,
    /// Last edited first
    all: Vec<(String, Option<SystemTime>)>,
    /// Fast mtime lookup by note path so previews avoid redundant `fs::metadata` syscalls
    edited: HashMap<String, SystemTime>,
    /// Note ID for today's daily journal entry (`Journal/YYYY-MM-DD`)
    today_journal: String,
    texts: Option<Arc<Texts>>,
    /// What is typed, and the rows for it by their names
    text: String,
    rows: Vec<String>,
    /// Count of name/path matches; rows from `inside..` matched only in the text
    inside: usize,
    /// The note currently beside the list, and the words highlighted there
    shown: Option<(String, Vec<String>)>,
    /// Persistent latest-only preview worker
    previews: PreviewWorker<PreviewRequest>,
}

impl Notes {
    fn words(text: &str) -> Vec<String> {
        text.to_lowercase()
            .split_whitespace()
            .map(String::from)
            .collect()
    }

    fn is_today_journal(&self, path: &str) -> bool {
        path == self.today_journal
    }

    /// Matching notes for a query, and how many matched by name/path
    fn matching(&self, text: &str) -> (Vec<&String>, usize) {
        match_notes(&self.all, &self.today_journal, self.texts.as_deref(), text)
    }

    fn rows(&mut self) {
        let (now, words) = (SystemTime::now(), Self::words(&self.text));
        let (found, named) = self.matching(&self.text);
        let rows: Vec<Row> = found
            .iter()
            .enumerate()
            .map(|(n, path)| {
                let mut row = row(path.to_string());
                if words.is_empty() {
                    row.section = Some(if self.is_today_journal(path) {
                        "Today".into()
                    } else {
                        age(self.edited.get(path.as_str()).copied(), now).into()
                    });
                }
                if n >= named {
                    row.section = Some("In the Text".into());
                    row.subtitle = self
                        .texts
                        .as_ref()
                        .and_then(|t| excerpt(&t.get(*path)?.0, &self.looked_for(path)))
                        .or(row.subtitle);
                }
                row
            })
            .collect();
        (self.rows, self.inside) = (found.into_iter().cloned().collect(), named);
        self.shell.set(rows);
        // The same note can now match with different search words
        if let Some((note, marked)) = self.shown.clone()
            && self.marks(&note) != marked
        {
            self.preview(note);
        }
    }

    /// What was typed if the note has it as a phrase, else each word individually
    fn looked_for(&self, note: &str) -> Vec<String> {
        let words = Self::words(&self.text);
        let whole = words.join(" ");
        if self
            .texts
            .as_ref()
            .and_then(|texts| texts.get(note))
            .is_some_and(|(_, lower)| lower.contains(&whole))
        {
            vec![whole]
        } else {
            words
        }
    }

    /// Words to highlight and scroll to in the preview when the note matched via its text
    fn marks(&self, note: &str) -> Vec<String> {
        if self.rows[self.inside.min(self.rows.len())..]
            .iter()
            .any(|n| n == note)
        {
            self.looked_for(note)
        } else {
            vec![]
        }
    }

    /// Schedules the editorial Markdown preview on the persistent latest-only worker, using
    /// already-loaded RAM text and mtime when available and coalescing rapid selection changes.
    fn preview(&mut self, note: String) {
        if note.is_empty() {
            return;
        }
        let find = self.marks(&note);
        self.shown = Some((note.clone(), find.clone()));
        let edited = self.edited.get(&note).copied();
        self.previews.request(PreviewRequest {
            note,
            find,
            vault: self.vault.clone(),
            texts: self.texts.clone(),
            edited,
        });
    }
}

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let view = |busy, empty: bool| View {
        id: "main".into(),
        accent: Accent::Secondary,
        input: Input::Query,
        search: Search::Title,
        sort: Sort::None,
        preview: true,
        placeholder: Some("Open Obsidian Note…".into()),
        icon: Icon::name("obsidian"),
        busy,
        // Only when the vault itself is empty, not when a query has no match
        empty: empty.then(|| "There are no notes in this vault".into()),
        ..Default::default()
    };
    // The window waits 40 ms for its first rows, and reading them is mostly faster. It is only busy if not
    shell.view(view(false, false));
    job(&shell.events(), SLOW, || {
        std::thread::sleep(Duration::from_millis(30))
    });
    let vault = settings.vault.clone();
    job(&shell.events(), NOTES, move || {
        notes(&vault).map(|(notes, pictures)| {
            // Stat modification times across 4 threads while the window waits
            let part = notes.len().div_ceil(4).max(1);
            let vault = &vault;
            let mut notes: Vec<_> = std::thread::scope(|scope| {
                let parts: Vec<_> = notes
                    .chunks(part)
                    .map(|part| {
                        scope.spawn(move || {
                            part.iter()
                                .map(|note| (note.clone(), edited(vault, note)))
                                .collect::<Vec<_>>()
                        })
                    })
                    .collect();
                parts
                    .into_iter()
                    .flat_map(|part| part.join().unwrap_or_default())
                    .collect()
            });
            notes.sort_by_key(|(_, at)| std::cmp::Reverse(*at));
            (notes, pictures)
        })
    });

    let preview_shell = shell.clone();
    let previews = PreviewWorker::new(
        |req: PreviewRequest| {
            let cached = req
                .texts
                .as_ref()
                .and_then(|texts| texts.get(&req.note))
                .map(|(text, _)| text.as_str());
            req.vault
                .preview_with_text(&req.note, req.find, cached, req.edited)
        },
        move |preview| {
            preview_shell.preview(preview);
        },
    );

    let mut notes = Notes {
        shell: shell.clone(),
        vault: Arc::new(Vault::new(settings.vault.clone(), HashMap::new())),
        all: vec![],
        edited: HashMap::new(),
        today_journal: journal_entry(&time::today()),
        texts: None,
        text: String::new(),
        rows: vec![],
        inside: 0,
        shown: None,
        previews,
    };
    let (mut reading, mut chosen) = (true, None::<String>);
    let mut opening = None;
    for event in &events {
        match event {
            Event::Done(SLOW, _) if reading => {
                shell.view(view(true, false));
            }
            Event::Done(NOTES, found) => {
                reading = false;
                match take::<
                    io::Result<(Vec<(String, Option<SystemTime>)>, HashMap<String, PathBuf>)>,
                >(found)
                {
                    Ok((all, pictures)) => {
                        let is_empty = all.is_empty();
                        notes.edited = all
                            .iter()
                            .filter_map(|(path, at)| Some((path.clone(), (*at)?)))
                            .collect();
                        (notes.all, notes.vault) =
                            (all, Arc::new(Vault::new(settings.vault.clone(), pictures)));
                        if is_empty {
                            shell.view(view(false, true));
                        }
                        notes.rows();
                        shell.done();
                        if !is_empty {
                            let (vault, names) = (
                                settings.vault.clone(),
                                notes
                                    .all
                                    .iter()
                                    .map(|(path, _)| path.clone())
                                    .collect::<Vec<_>>(),
                            );
                            job(&shell.events(), TEXTS, move || texts(&vault, &names));
                        }
                    }
                    Err(error) if error.kind() == io::ErrorKind::NotFound => {
                        shell.error(format!("Vault not found: {}", text::path(&settings.vault)));
                    }
                    Err(error) => {
                        shell.error(format!(
                            "Could not read {}: {error}",
                            text::path(&settings.vault)
                        ));
                    }
                }
            }
            Event::Done(TEXTS, loaded) => {
                notes.texts = Some(Arc::new(take(loaded)));
                if !notes.text.trim().is_empty() {
                    notes.rows();
                }
            }
            Event::Shell(FromShell::Query(typed)) => {
                notes.text = typed.text;
                if !reading {
                    notes.rows();
                }
            }
            Event::Shell(FromShell::Select(select)) => notes.preview(select.id),
            Event::Shell(FromShell::Pick(pick)) if chosen.is_none() => {
                // Enter can come before the rows for the last key, so match against `pick.query`
                let id = if pick.query == notes.text {
                    notes.rows.contains(&pick.id).then_some(pick.id)
                } else {
                    let (found, _) = notes.matching(&pick.query);
                    found
                        .iter()
                        .find(|p| ***p == pick.id)
                        .or(found.first())
                        .map(|p| (*p).clone())
                };
                if let Some(id) = id.filter(|id| !id.is_empty()) {
                    chosen = Some(id);
                    shell.close();
                }
            }
            // Only now, so that Obsidian can have the focus
            Event::Shell(FromShell::Closed(_)) => {
                notes.previews.cancel();
                let Some(note) = chosen.take() else { return };
                let (common, url) = (
                    settings.common.clone(),
                    format!(
                        "obsidian://open?vault={}&file={}",
                        encoded(&settings.name).replace('/', "%2F"),
                        encoded(&note)
                    ),
                );
                opening = Some(note);
                job(&shell.events(), OPEN, move || common.open(&url));
            }
            Event::Done(OPEN, opened) => {
                let note = opening.as_deref().unwrap_or_default();
                notify::send(
                    &settings.common,
                    match take::<Result<(), RunError>>(opened) {
                        Ok(()) => Notice {
                            title: "Opened in Obsidian:",
                            body: note,
                            urgency: Urgency::Low,
                            icon: "nix-mascot-with-notebook",
                            tag: "obsidian",
                            ms: 1200,
                            transient: true,
                            ..Default::default()
                        },
                        Err(_) => Notice {
                            title: "Could not open the note:",
                            body: note,
                            urgency: Urgency::Critical,
                            icon: "nix-mascot-confused",
                            tag: "obsidian",
                            ..Default::default()
                        },
                    },
                );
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
        assert_eq!(
            encoded("Work/Über & #1 100%? it's.md-_~"),
            "Work/%C3%9Cber%20%26%20%231%20100%25%3F%20it%27s.md-_~"
        );
    }

    #[test]
    fn rows_of_notes() {
        let deep = row("Work/Ideas/A, B".into());
        assert_eq!(
            (
                deep.id.as_str(),
                deep.title.as_str(),
                deep.subtitle.as_deref(),
                deep.keywords.as_deref()
            ),
            (
                "Work/Ideas/A, B",
                "A, B",
                Some("Work / Ideas"),
                Some("Work/Ideas/A, B")
            )
        );
        let top = row("Inbox".into());
        assert_eq!((top.title.as_str(), top.subtitle), ("Inbox", None));
    }

    #[test]
    fn names_and_folders() {
        let of = |text: &str| {
            let words = Notes::words(text);
            let mut found: Vec<_> = [
                "Garden/Seeds",
                "Old Garden",
                "Garden",
                "Work/Gardening",
                "Kindergarden",
            ]
            .iter()
            .filter_map(|path| Some((rank(path, &words)?, *path)))
            .collect();
            found.sort();
            found.into_iter().map(|(_, path)| path).collect::<Vec<_>>()
        };
        assert_eq!(
            of("garden"),
            [
                "Garden",
                "Work/Gardening",
                "Old Garden",
                "Kindergarden",
                "Garden/Seeds"
            ]
        );
        assert_eq!(of("seeds garden"), ["Garden/Seeds"]);
        assert!(of("grdn").is_empty());
    }

    #[test]
    fn around_the_word() {
        let words = Notes::words("pressure");
        assert_eq!(
            excerpt(
                "# Title\n- [ ] The **pressure** of [[Tyres|the tyres]]",
                &words
            )
            .as_deref(),
            Some("The pressure of the tyres")
        );
        assert_eq!(
            excerpt(
                "one two three four five six seven eight pressure nine",
                &words
            )
            .as_deref(),
            Some("…five six seven eight pressure nine")
        );
        assert_eq!(excerpt("nothing", &words), None);
        assert_eq!(
            excerpt("The weather\nthe small sensor", &Notes::words("the sensor")).as_deref(),
            Some("the small sensor")
        );
    }

    #[test]
    fn accents_and_capitals_do_not_count() {
        let mut paths = ["Zebra", "Übung", "apple", "Vase", "Apfel", "Tee/b", "Tee/A"];
        paths.sort_by_key(|path| order(path));
        assert_eq!(
            paths,
            ["Apfel", "apple", "Tee/A", "Tee/b", "Übung", "Vase", "Zebra"]
        );
    }

    #[test]
    fn preview_worker_coalesces_and_drops_stale_generations() {
        use std::sync::mpsc::channel;

        let (started_tx, started_rx) = channel();
        let (release_tx, release_rx) = channel();
        let rendered = Arc::new(Mutex::new(vec![]));
        let delivered = Arc::new(Mutex::new(vec![]));
        let (r_log, d_log) = (rendered.clone(), delivered.clone());

        let worker = PreviewWorker::new(
            move |id: u32| {
                r_log.lock().unwrap().push(id);
                if id == 1 {
                    started_tx.send(()).unwrap();
                    release_rx.recv().unwrap();
                }
                id
            },
            move |id: u32| {
                d_log.lock().unwrap().push(id);
            },
        );

        worker.request(1);
        started_rx.recv().unwrap();
        // Rapidly queue 2..=50 while generation 1 is still rendering
        for id in 2..=50 {
            worker.request(id);
        }
        release_tx.send(()).unwrap();
        drop(worker);

        // Generation 1 started rendering before 2..=50 arrived, intermediates 2..49 were coalesced,
        // and stale generation 1 was dropped before delivery so only 50 reached the shell.
        assert_eq!(*rendered.lock().unwrap(), vec![1, 50]);
        assert_eq!(*delivered.lock().unwrap(), vec![50]);

        // Sequential non-stale requests still deliver every generation in order
        let (done_tx, done_rx) = channel();
        let delivered_seq = Arc::new(Mutex::new(vec![]));
        let d_seq = delivered_seq.clone();
        let worker = PreviewWorker::new(
            |id: u32| id,
            move |id: u32| {
                d_seq.lock().unwrap().push(id);
                done_tx.send(id).unwrap();
            },
        );
        worker.request(10);
        assert_eq!(done_rx.recv().unwrap(), 10);
        worker.request(20);
        assert_eq!(done_rx.recv().unwrap(), 20);
        drop(worker);
        assert_eq!(*delivered_seq.lock().unwrap(), vec![10, 20]);
    }

    #[test]
    fn age_groups() {
        let now = SystemTime::now();
        let days = |d: u64| Some(now - Duration::from_secs(d * 86400 + 60));
        assert_eq!(age(Some(now), now), "Last 24 Hours");
        assert_eq!(age(days(3), now), "Last 7 Days");
        assert_eq!(age(days(14), now), "Last 30 Days");
        assert_eq!(age(days(60), now), "Earlier");
        assert_eq!(age(None, now), "Earlier");
    }

    #[test]
    fn default_view_pins_today_journal_and_hides_other_journals() {
        let now = SystemTime::now();
        let entries = |paths: &[&str]| -> Vec<(String, Option<SystemTime>)> {
            paths
                .iter()
                .map(|p| ((*p).to_string(), Some(now)))
                .collect()
        };
        let mut texts = HashMap::new();
        texts.insert(
            "Journal/2026-04-19".to_string(),
            (
                "Remember dentist appointment".to_string(),
                "remember dentist appointment".to_string(),
            ),
        );
        let today = journal_entry("2026-04-20");

        // Today's journal is older than Recent and yesterday's journal, yet pinned first
        let all = entries(&[
            "Recent",
            "Journal/2026-04-19",
            "Journal Notes",
            "Journal/2026-04-20",
            "Journal/Archive/2025-12-31",
            "Work/Journal",
        ]);
        let (default_rows, named) = match_notes(&all, &today, Some(&texts), "");
        assert_eq!(
            default_rows,
            vec![
                &"Journal/2026-04-20".to_string(),
                &"Recent".to_string(),
                &"Journal Notes".to_string(),
                &"Work/Journal".to_string(),
            ]
        );
        assert_eq!(named, 4);
        assert_eq!(
            match_notes(&all, &today, Some(&texts), "   ").0,
            default_rows
        );

        // Searching finds hidden journal entries by name and inside text
        let (by_date, _) = match_notes(&all, &today, Some(&texts), "2026-04-19");
        assert_eq!(by_date, vec![&"Journal/2026-04-19".to_string()]);
        let (by_text, named_text) = match_notes(&all, &today, Some(&texts), "dentist");
        assert_eq!(by_text, vec![&"Journal/2026-04-19".to_string()]);
        assert_eq!(named_text, 0);

        // When today's journal is already the most recent file, it is not duplicated
        let already_first = entries(&["Journal/2026-04-20", "Recent"]);
        assert_eq!(
            match_notes(&already_first, &today, None, "").0,
            vec![&"Journal/2026-04-20".to_string(), &"Recent".to_string()]
        );

        // When today's journal does not exist, all other journal entries are still excluded
        let no_today = entries(&["Journal/2026-04-19", "Recent", "Journal/2026-04-18"]);
        assert_eq!(
            match_notes(&no_today, &today, None, "").0,
            vec![&"Recent".to_string()]
        );
    }
}
