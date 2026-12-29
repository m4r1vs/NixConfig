//! Pinned and essential tabs of all browsers with our extension, from `nixos-browser-ctl`. It is asked at each
//! opening, as the numbers of tabs are new after a restart of the browser
use crate::common::{notify, prelude::*, run};
use serde_json::Value;
use std::{collections::HashMap, path::PathBuf, sync::Arc};

#[derive(Deserialize)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
    /// nixos-browser-ctl
    pub browser_ctl: String,
    pub hyprctl: String,
    /// The class of the window of each browser, by the name that nixos-browser-ctl has for it
    pub windows: HashMap<String, String>,
}

const LIST: u64 = 1;
const FOCUS: u64 = 2;

/// What `list-pinned-tabs --json` prints
#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
struct Answer { ok: bool, error: Option<String>, browsers: Vec<Browser>, tabs: Option<Vec<Value>> }
#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
struct Browser { browser: String, browser_name: String, ok: bool, error: Option<String> }
#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
struct Info { id: Value, browser: Option<String>, label: Option<String>, custom_label: Option<String>, url: Option<String>, icon_path: Option<PathBuf>, space_name: Option<String> }

struct Tab {
    /// `BROWSER:ID`, which `focus-tab` takes
    id: String,
    browser: String,
    title: String,
    /// Site and space
    place: String,
    icon: Option<PathBuf>,
    /// In lower case, to search in
    name: Vec<char>,
    url: Vec<char>,
}

/// One line without control characters and without several spaces in a row. Unicode has two line breaks that are no control characters
fn clean(text: &str) -> String { text.split(|c: char| c.is_control() || matches!(c, ' ' | '\u{2028}' | '\u{2029}')).filter(|part| !part.is_empty()).collect::<Vec<_>>().join(" ") }

/// A page can give itself any name, and an address with data in it can be very long. This much is searched
const MOST: usize = 500;

/// Without what all have
fn bare(url: &str) -> String {
    let url = clean(url);
    let url = url.strip_prefix("https://").or(url.strip_prefix("http://")).unwrap_or(&url);
    url.strip_prefix("www.").unwrap_or(url).trim_end_matches('/').into()
}

fn site(bare: &str) -> String {
    let site = bare.split(['/', '?', '#']).next().unwrap_or_default();
    if site.chars().count() > 56 { site.chars().take(55).chain(['…']).collect() } else { site.into() }
}

fn lower(text: &str) -> Vec<char> { text.to_lowercase().chars().collect() }

impl Tab {
    fn new(info: Info) -> Option<Self> {
        let number = match &info.id { Value::String(id) => id.clone(), Value::Number(id) => id.to_string(), _ => return None };
        let browser = info.browser.unwrap_or_default();
        let url = bare(info.url.as_deref().unwrap_or_default());
        let space = info.space_name.as_deref().map(clean).filter(|space| space != "Pinned");
        let title = [&info.custom_label, &info.label, &info.url].into_iter().flatten().map(|name| clean(name)).find(|name| !name.is_empty()).unwrap_or_else(|| "Untitled".into());
        let title: String = title.chars().take(MOST).collect();
        Some(Self {
            id: if browser.is_empty() { number } else { format!("{browser}:{number}") },
            browser,
            place: [Some(site(&url)), space].into_iter().flatten().filter(|part| !part.is_empty()).collect::<Vec<_>>().join("  ·  "),
            // The browser may have deleted it
            icon: info.icon_path.filter(|path| path.is_file()),
            name: lower(&title),
            url: lower(&url).into_iter().take(MOST).collect(),
            title,
        })
    }
    fn row(&self, busy: bool) -> Row {
        Row {
            subtitle: Some(self.place.clone()).filter(|place| !place.is_empty()),
            icon: self.icon.clone().map(|path| Icon { path: Some(path), ..Default::default() }).or(Icon::name("web")),
            state: if busy { vec![State::Busy] } else { vec![] },
            ..Row::new(&self.id, &self.title)
        }
    }

    /// How well it fits, less is better. `None` if a word is nowhere. A word counts by where it is: at the start of
    /// the title, at the start of a word there, inside of it, in the URL, and last if only its letters are there in
    /// this order (`ghpr` for GitHub Pull Requests), those closest together first
    fn rank(&self, words: &[Vec<char>]) -> Option<usize> {
        if self.name == words.join(&' ') { return Some(0) }
        words.iter().map(|word| {
            Some(1000 * match found(&self.name, word) {
                Some(at) => at,
                None if found(&self.url, word).is_some() => 4,
                None => return apart(&self.name, word).map(|gaps| 5000 + gaps).or_else(|| apart(&self.url, word).map(|gaps| 6000 + gaps)),
            })
        }).sum()
    }
}

/// The best place of a word: 1 at the start, 2 at the start of a word, 3 inside
fn found(text: &[char], word: &[char]) -> Option<usize> {
    text.windows(word.len()).enumerate().filter(|(_, part)| *part == word).map(|(at, _)| match at {
        0 => 1,
        _ if !text[at - 1].is_alphanumeric() => 2,
        _ => 3,
    }).min()
}

/// How many others are between the letters of a word, where they are closest together
fn apart(text: &[char], word: &[char]) -> Option<usize> {
    (0..text.len()).filter(|&at| text[at] == word[0]).filter_map(|start| {
        let mut left = word.iter().peekable();
        let end = (start..text.len()).find(|&at| { left.next_if_eq(&&text[at]); left.peek().is_none() })?;
        Some(end + 1 - start - word.len())
    }).min()
}

/// The tabs, and the browsers that did not answer. An error is a text for the window
fn list(settings: &Settings) -> Result<(Vec<Tab>, Vec<String>), String> {
    // It prints an error as JSON too and then fails, and `run` only gives us what a program without a failure prints
    let output = run::run(&["/bin/sh", "-c", r#""$0" list-pinned-tabs --json; exit 0"#, &settings.browser_ctl], None, Duration::from_secs(4));
    let output = output.map_err(|error| if error == RunError::Timeout { "The browser did not answer in time".into() } else { error.to_string() })?;
    let Ok(answer) = serde_json::from_str::<Answer>(&output.stdout) else { return Err("No browser connected to nixos-browser-ctl".into()) };
    let (good, bad): (Vec<_>, Vec<_>) = answer.browsers.into_iter().partition(|browser| browser.ok);
    match answer.tabs {
        Some(tabs) if answer.ok && (!good.is_empty() || bad.is_empty()) => Ok((
            tabs.into_iter().filter_map(|tab| Tab::new(serde_json::from_value(tab).ok()?)).collect(),
            bad.into_iter().map(|browser| if browser.browser_name.is_empty() { browser.browser } else { browser.browser_name }).collect(),
        )),
        _ => Err(answer.error.or_else(|| bad.into_iter().find_map(|browser| browser.error)).unwrap_or_else(|| "Failed to query pinned tabs from browser".into())),
    }
}

struct Pins {
    shell: Shell,
    settings: Arc<Settings>,
    tabs: Vec<Tab>,
    /// What is typed, as far as the rows are for it
    text: String,
    loading: bool,
    status: Option<String>,
    /// The tab that the browser is switching to
    switching: Option<String>,
}

impl Pins {
    fn load(&mut self) {
        self.loading = true;
        let settings = self.settings.clone();
        job(&self.shell.events(), LIST, move || list(&settings));
    }
    fn view(&self) {
        let empty = if self.tabs.is_empty() { "No pinned tabs found." } else { "No pinned tab with this name" };
        self.shell.view(View {
            id: "main".into(), input: Input::Query, sort: Sort::None, icon: Icon::name("pin"), placeholder: Some("Jump to Pinned Tab…".into()),
            busy: self.loading || self.switching.is_some(), status: self.status.clone(), empty: Some(empty.into()), ..Default::default()
        });
    }
    /// Those that fit to a text, the best first, else in the order of the browser
    fn matching(&self, text: &str) -> Vec<&Tab> {
        let words: Vec<Vec<char>> = text.split_whitespace().map(lower).collect();
        if words.is_empty() { return self.tabs.iter().collect() }
        let mut found: Vec<_> = self.tabs.iter().filter_map(|tab| Some((tab.rank(&words)?, tab))).collect();
        found.sort_by_key(|(rank, _)| *rank);
        found.into_iter().map(|(_, tab)| tab).collect()
    }
    fn rows(&self) { self.shell.set(self.matching(&self.text).into_iter().map(|tab| tab.row(self.switching.as_ref() == Some(&tab.id))).collect()); }

    /// Enter can come before the rows for the last key, and then the row is one for an older text
    fn chosen(&self, pick: &Pick) -> Option<String> {
        let tabs = self.matching(&pick.query);
        let known = pick.query == self.text && tabs.iter().any(|tab| tab.id == pick.id);
        if known { Some(pick.id.clone()) } else { tabs.first().map(|tab| tab.id.clone()) }
    }
    fn switch(&mut self, id: String) {
        let (program, tab) = (self.settings.browser_ctl.clone(), id.clone());
        self.switching = Some(id);
        job(&self.shell.events(), FOCUS, move || run::run(&[&program, "focus-tab", &tab], None, Duration::from_secs(5)).is_ok());
        self.rows();
        self.view();
    }
    /// The window of a tab, `None` for a browser that we do not know
    fn window(&self, id: &str) -> Option<&String> { self.settings.windows.get(&self.tabs.iter().find(|tab| tab.id == id)?.browser) }
}

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let mut pins = Pins { shell, settings: Arc::new(settings), tabs: vec![], text: String::new(), loading: false, status: None, switching: None };
    pins.load();
    pins.view();
    // The class of the window that gets the focus when ours is gone
    let mut focus = None;
    for event in events {
        match event {
            Event::Done(LIST, result) => {
                pins.loading = false;
                match take::<Result<(Vec<Tab>, Vec<String>), String>>(result) {
                    Ok((tabs, silent)) => {
                        pins.tabs = tabs;
                        pins.status = Some(silent.join(", ")).filter(|names| !names.is_empty()).map(|names| format!("No answer from {names}"));
                        pins.rows();
                        pins.view();
                    }
                    // Not the tabs of a browser that is gone
                    Err(error) => {
                        pins.tabs.clear();
                        pins.rows();
                        pins.view();
                        // One line, a longer one would make the window wider
                        let long = error.chars().count() > 80;
                        pins.shell.error(if long { error.chars().take(79).chain(['…']).collect() } else { error });
                    }
                }
            }
            Event::Shell(FromShell::Query(typed)) => {
                pins.text = typed.text;
                pins.rows();
            }
            Event::Shell(FromShell::Pick(pick)) if pins.switching.is_none() => if let Some(id) = pins.chosen(&pick) {
                pins.text = pick.query;
                pins.switch(id);
            }
            Event::Done(FOCUS, worked) => {
                let id = pins.switching.take().unwrap_or_default();
                let (worked, open) = (take::<bool>(worked), !pins.shell.is_closed());
                let error = format!("Failed to switch to tab {id}");
                match (worked, open) {
                    (true, true) => {
                        focus = pins.window(&id).cloned();
                        pins.shell.close();
                    }
                    (true, false) => return,
                    (false, true) => {
                        pins.load();
                        pins.rows();
                        pins.view();
                        pins.shell.error(error);
                    }
                    (false, false) => {
                        let tag = Notice { urgency: Urgency::Low, icon: "nix-mascot-panicked", tag: "rofi-pinned-tabs", ms: 2500, transient: true, ..Default::default() };
                        return notify::send(&pins.settings.common, Notice { title: "Pinned Tabs", body: &error, ..tag });
                    }
                }
            }
            Event::Shell(FromShell::Closed(_)) => {
                // Only now, as the shell gives the focus back to the window that had it before
                if let Some(class) = &focus {
                    let _ = run::run(&[&pins.settings.hyprctl, "dispatch", &format!("hl.dsp.focus({{ window = 'class:^({class})$' }})")], None, Duration::from_secs(2));
                }
                // Else there is still something to say if the browser does not do it
                if pins.switching.is_none() { return }
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tab(title: &str, url: &str) -> Tab { Tab::new(Info { id: title.into(), label: Some(title.into()), url: Some(url.into()), ..Default::default() }).unwrap() }
    fn best(tabs: &[(&str, &str)], text: &str) -> Vec<String> {
        let words: Vec<_> = text.split_whitespace().map(lower).collect();
        let tabs: Vec<_> = tabs.iter().map(|(title, url)| tab(title, url)).collect();
        let mut found: Vec<_> = tabs.iter().filter_map(|tab| Some((tab.rank(&words)?, &tab.title))).collect();
        found.sort_by_key(|(rank, _)| *rank);
        found.into_iter().map(|(_, title)| title.clone()).collect()
    }

    #[test]
    fn urls() {
        assert_eq!(bare("https://www.example.com/a/?b=1#c"), "example.com/a/?b=1#c");
        assert_eq!(bare("http://example.com//"), "example.com");
        assert_eq!(site("example.com/a/?b"), "example.com");
        assert_eq!(site("example.com?b"), "example.com");
        assert_eq!(site(&"a".repeat(56)), "a".repeat(56));
        assert_eq!(site(&"ä".repeat(57)), "ä".repeat(55) + "…");
        assert_eq!(clean(" a\n\tb   c\u{1f}\u{2028}d\u{2029}"), "a b c d");
    }

    #[test]
    fn names() {
        let title = |label: Option<&str>, custom: Option<&str>, url: Option<&str>| {
            Tab::new(Info { id: 7.into(), label: label.map(Into::into), custom_label: custom.map(Into::into), url: url.map(Into::into), ..Default::default() }).unwrap().title
        };
        assert_eq!(title(Some("Inbox"), Some("Mail"), Some("https://example.com")), "Mail");
        assert_eq!(title(Some("In\nbox"), Some(" "), None), "In box");
        assert_eq!(title(None, None, Some("https://example.com/")), "https://example.com/");
        assert_eq!(title(None, None, None), "Untitled");
        assert!(Tab::new(Info::default()).is_none());
    }

    #[test]
    fn the_title_decides() {
        let tabs = [
            ("Reading List", "https://example.org/mail"), ("Hotmail", ""), ("Work Mail", ""), ("Mailing Lists", ""), ("Mail", ""), ("My Archive in Light", ""), ("Other", ""),
        ];
        assert_eq!(best(&tabs, "MAIL"), ["Mail", "Mailing Lists", "Work Mail", "Hotmail", "Reading List", "My Archive in Light"]);
        // All words, in any order, some in the title and some in the URL
        assert_eq!(best(&tabs, "list example"), ["Reading List"]);
        assert_eq!(best(&tabs, "mail work"), ["Work Mail"]);
        assert!(best(&tabs, "mail zebra").is_empty());
        // Not as well as it fits, in the order of the browser
        assert_eq!(best(&[("B Mail", ""), ("A Mail", "")], "mail"), ["B Mail", "A Mail"]);
    }

    #[test]
    fn letters_apart() {
        let tabs = [("Going Home, a Poem Read Aloud", ""), ("GitHub Pull Requests", ""), ("Notes", "example.org/great-harbour/open/rows"), ("Weather", "")];
        assert_eq!(best(&tabs, "ghpr"), ["GitHub Pull Requests", "Going Home, a Poem Read Aloud", "Notes"]);
        assert_eq!(apart(&lower("xaxxbab"), &lower("ab")), Some(0));
        assert_eq!(apart(&lower("ab"), &lower("ba")), None);
    }

    #[test]
    fn long_and_foreign_texts() {
        assert_eq!(best(&[("Größe", "")], "GRÖSSE größe"), Vec::<String>::new());
        assert_eq!(best(&[("Größe ändern", "")], "ÄND grö"), ["Größe ändern"]);
        let data = format!("data:text/html,{}", "ab".repeat(200_000));
        let start = std::time::Instant::now();
        assert_eq!(best(&[("Page", &data)], "zz"), Vec::<String>::new());
        // Letters apart takes the square of the length for this one
        let long = tab(&"a".repeat(100_000), &data);
        assert_eq!((long.title.len(), long.name.len(), long.url.len()), (MOST, MOST, MOST));
        assert!(start.elapsed() < Duration::from_secs(1));
    }
}
