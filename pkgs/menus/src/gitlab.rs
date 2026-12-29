//! Open merge requests that are assigned to the user or wait for their review, and what to do with one.
//!
//! The list is searched here, by whole words. The shell also takes a title that only has the letters somewhere, and a
//! long one has those of many words
use crate::common::{clip, http, notify, prelude::*, run};
use serde_json::Value;
use std::{collections::BTreeMap, fs, sync::Arc};

#[derive(Deserialize)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
    pub url: String,
    pub username: String,
    /// Has the token, which is nowhere else
    pub token_file: String,
    /// What the names of all projects begin with, so it is not worth showing
    #[serde(default)]
    pub project_prefix: String,
    /// `None` without Computer, then there is no review and no diagnosis
    pub ask: Option<Ask>,
}
/// The texts have names in them that are replaced, see `Mr::fill`
#[derive(Deserialize)]
pub struct Ask { pub hey_computer: String, pub review: String, pub diagnose: String }

const ASSIGNED: u64 = 1;
const REVIEW: u64 = 2;
const DONE: u64 = 3;

/// What GitLab says about one
#[derive(Deserialize, Default)]
#[serde(default)]
struct Answer {
    iid: u64, project_id: u64, title: Option<String>, web_url: Option<String>, source_branch: Option<String>, target_branch: Option<String>, sha: Option<String>,
    draft: Option<bool>, work_in_progress: Option<bool>, references: References, author: Author,
}
#[derive(Deserialize, Default)]
#[serde(default)]
struct References { full: Option<String> }
#[derive(Deserialize, Default)]
#[serde(default)]
struct Author { username: Option<String> }

#[derive(Clone, Debug)]
struct Mr {
    iid: u64, project_id: u64,
    /// `group/project`, and only its last part
    path: String, project: String,
    title: String, url: String, branch: String, target: String, sha: String, author: String,
    draft: bool,
    /// Else it is only assigned to the user
    review: bool,
}

/// Other people write these. Without line breaks nobody can add lines to a prompt. Unicode has two that are no control characters
fn clean(text: Option<String>) -> String {
    text.unwrap_or_default().split(|c: char| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}')).filter(|part| !part.is_empty()).collect::<Vec<_>>().join(" ").trim().into()
}
fn cut(text: &str, most: usize) -> String {
    if text.chars().count() > most { text.chars().take(most - 1).chain(['…']).collect() } else { text.into() }
}

/// The name of a branch as one word of a shell. Git allows `;`, `$` and quotes in it, and the prompts have commands
/// with it that Computer runs. What people really use stays as it is
fn word(branch: &str) -> String {
    let plain = |c: char| c.is_alphanumeric() || "/._-+@".contains(c);
    if branch.chars().all(plain) { branch.into() } else { format!("'{}'", branch.replace('\'', r"'\''")) }
}
/// Every word is in the title or in the keywords
fn fits(row: &Row, text: &str) -> bool {
    let (title, more) = (row.title.to_lowercase(), row.keywords.as_deref().unwrap_or_default().to_lowercase());
    text.to_lowercase().split_whitespace().all(|word| title.contains(word) || more.contains(word))
}

impl Mr {
    fn new(answer: Answer, review: bool, prefix: &str) -> Option<Self> {
        let url = clean(answer.web_url);
        if !url.starts_with("https://") && !url.starts_with("http://") { return None }
        let full = clean(answer.references.full);
        // Without the number, `group/project!12`
        let path = full.rsplit_once('!').filter(|(_, number)| !number.is_empty() && number.bytes().all(|b| b.is_ascii_digit())).map_or(full.as_str(), |(path, _)| path);
        let name = path.rsplit('/').next().unwrap_or_default();
        Some(Self {
            iid: answer.iid, project_id: answer.project_id, project: name.strip_prefix(prefix).unwrap_or(name).into(), path: path.into(),
            title: clean(answer.title), url, branch: clean(answer.source_branch), target: clean(answer.target_branch), sha: clean(answer.sha), author: clean(answer.author.username),
            draft: answer.draft.or(answer.work_in_progress).unwrap_or(false), review,
        })
    }
    fn name(&self) -> String { format!("!{} {}", self.iid, self.title) }
    fn place(&self, project: &str) -> String { [project, &self.branch].into_iter().filter(|part| !part.is_empty()).collect::<Vec<_>>().join("  ·  ") }
    fn icon(&self) -> Option<Icon> { Icon::name(if self.review { "review" } else { "assigned" }) }
    fn row(&self) -> Row {
        Row {
            subtitle: Some(self.place(&cut(&self.project, 15))), keywords: Some(format!("{} {}", self.project, self.branch)), icon: self.icon(),
            hint: self.draft.then(|| "Draft".into()),
            state: if self.draft { vec![State::Quiet] } else if self.review { vec![State::Active] } else { vec![] },
            ..Row::new(&self.url, self.name())
        }
    }
    /// A prompt with what is known about this one. In one go, so that a title with `{sha}` in it stays as it is
    fn fill(&self, prompt: &str) -> String {
        let (mut text, mut rest) = (String::new(), prompt);
        while let Some(at) = rest.find('{') {
            text.push_str(&rest[..at]);
            rest = &rest[at..];
            let value = rest.split_once('}').and_then(|(name, after)| Some((self.value(&name[1..])?, after)));
            match value {
                Some((value, after)) => { text.push_str(&value); rest = after }
                None => { text.push('{'); rest = &rest[1..] }
            }
        }
        text + rest
    }
    fn value(&self, name: &str) -> Option<String> {
        Some(match name {
            "iid" => self.iid.to_string(),
            "project" => if self.path.is_empty() { &self.project } else { &self.path }.clone(),
            "project_path" => self.path.clone(),
            "project_id" => self.project_id.to_string(),
            "title" => self.title.clone(),
            "url" => self.url.clone(),
            "source_branch" => word(&self.branch),
            "target_branch" => word(&self.target),
            "sha" => self.sha.clone(),
            "draft" => self.draft.to_string(),
            "author" => self.author.clone(),
            _ => return None,
        })
    }
}

/// Why not all are there. The last one says the most
#[derive(Clone, Debug, PartialEq, PartialOrd, Eq, Ord)]
enum Problem { Unreachable, Refused, NoToken(String) }
impl Problem {
    fn text(&self) -> &str {
        match self { Self::Unreachable => "GitLab is not reachable", Self::Refused => "GitLab does not accept the token", Self::NoToken(text) => text }
    }
}

type Found = (Vec<Mr>, Option<Problem>);

/// All pages of one of the two lists. If one of them fails, those before it still count
fn fetch(settings: &Settings, review: bool) -> Found {
    let token = match fs::read_to_string(&settings.token_file) {
        Ok(token) => token.replace(['\r', '\n'], ""),
        Err(_) => return (vec![], Some(Problem::NoToken(format!("Missing PAT file: {}", settings.token_file)))),
    };
    if token.trim().is_empty() { return (vec![], Some(Problem::NoToken("The GitLab token file is empty".into()))) }
    let who = if review { "reviewer_username" } else { "assignee_username" };
    let list = format!("{}/api/v4/merge_requests?state=opened&scope=all&per_page=50&{who}={}", settings.url.trim_end_matches('/'), http::encode(&settings.username));
    let (mut found, mut page) = (vec![], 1);
    loop {
        let url = if page == 1 { list.clone() } else { format!("{list}&page={page}") };
        let reply = match http::get(&settings.common, http::Request { url: &url, headers: &[("PRIVATE-TOKEN", &token)], ..Default::default() }) {
            Ok(reply) if reply.ok() => reply,
            Ok(reply) if matches!(reply.status, 401 | 403) => return (found, Some(Problem::Refused)),
            _ => return (found, Some(Problem::Unreachable)),
        };
        let Ok(all) = reply.json::<Vec<Value>>() else { return (found, Some(Problem::Unreachable)) };
        found.extend(all.into_iter().filter_map(|one| Mr::new(serde_json::from_value(one).ok()?, review, &settings.project_prefix)));
        match reply.headers.get("x-next-page").and_then(|next| next.parse().ok()) {
            // Always forward, whatever the server says
            Some(next) if next > page => page = next,
            _ => return (found, None),
        }
    }
}

/// How something ended that the user chose
enum Work { Copied(&'static str, String, bool), Opened(bool), Asked { url: String, said: String, result: Result<(), RunError> } }

struct Gitlab {
    shell: Shell,
    settings: Arc<Settings>,
    /// What each of the two requests has found
    assigned: Option<Found>,
    review: Option<Found>,
    /// By their URL
    all: BTreeMap<String, Mr>,
    /// What is in the field of the list, or was when it was left
    text: String,
    /// The page of this one is shown
    open: Option<String>,
    /// Something was chosen that is not done yet, a row of `open` or of one that was left
    working: Option<&'static str>,
}

impl Gitlab {
    fn load(&self) {
        for (id, review) in [(ASSIGNED, false), (REVIEW, true)] {
            let settings = self.settings.clone();
            job(&self.shell.events(), id, move || fetch(&settings, review));
        }
    }
    /// One where the user is both waits for the review
    fn merge(&mut self) {
        let of = |found: &Option<Found>| found.iter().flat_map(|(all, _)| all.clone()).collect::<Vec<_>>();
        self.all = of(&self.assigned).into_iter().chain(of(&self.review)).map(|mr| (mr.url.clone(), mr)).collect();
    }

    /// Those for a text, in the same order
    fn matching(&self, text: &str) -> Vec<Row> { self.all.values().map(Mr::row).filter(|row| fits(row, text)).collect() }
    /// `back` is the one whose page was left
    fn list(&self, back: Option<String>) {
        let problem = [&self.assigned, &self.review].into_iter().flatten().filter_map(|(_, problem)| problem.as_ref()).max();
        let none = self.all.is_empty();
        let empty = if none { "Nothing assigned to you and no review requested" } else { "No merge request with this text" };
        let page = |busy| View {
            id: "main".into(), input: Input::Query, sort: Sort::None, icon: Icon::name("assigned"), placeholder: Some("Search GitLab MRs…".into()), select: back.clone(), busy,
            empty: (!none || problem.is_none()).then(|| empty.into()), ..Default::default()
        };
        let busy = self.assigned.is_none() || self.review.is_none();
        // First the page if it is another one, but not without `busy` before its rows are there
        self.shell.view(View { query: back.is_some().then(|| self.text.clone()), ..page(true) });
        self.shell.set(self.matching(&self.text));
        if busy { return }
        self.shell.view(page(false));
        if let Some(problem) = problem {
            self.shell.error(cut(&if none { problem.text().into() } else { format!("Some merge requests are missing: {}", problem.text()) }, 80));
        }
    }

    /// What can be done with one. `new` is without what was typed or selected there the last time
    fn actions(&self, mr: &Mr, new: bool) {
        self.shell.view(View {
            id: format!("mr:{}", mr.url), parent: Some("main".into()), search: Search::Title, icon: mr.icon(), placeholder: Some("Select an Action…".into()),
            busy: self.working.is_some(), select: new.then(|| "open".into()), query: new.then(String::new),
            body: Some(Body {
                // A longer line would make the window wider
                text: Some(mr.name()), detail: Some(cut(&mr.place(&mr.project), 64)), icon: mr.icon(), state: if mr.review && !mr.draft { State::Active } else { State::Other }, ..Default::default()
            }),
            ..Default::default()
        });
        let row = |id: &str, icon: &str, title: &str, state: Option<State>| Row {
            icon: Icon::name(icon), state: state.into_iter().chain((self.working == Some(id)).then_some(State::Busy)).collect(), ..Row::new(id, title)
        };
        let mut rows = vec![row("open", "open", "Open in GitLab", None), row("copy-url", "link", "Copy URL", None), row("copy-branch", "branch", "Copy Branch", None)];
        if self.settings.ask.is_some() {
            rows.extend([row("review", "review", "Summarize & Review MR", Some(State::Active)), row("diagnose", "diagnose", "Diagnose Failed Pipeline", Some(State::Active))]);
        }
        self.shell.set(rows);
    }
    fn shown(&self) -> Option<&Mr> { self.all.get(self.open.as_ref()?) }

    fn act(&mut self, action: &str) {
        let Some(mr) = self.shown().cloned().filter(|_| self.working.is_none()) else { return };
        let (settings, events) = (self.settings.clone(), self.shell.events());
        let copy = |what, text: String| job(&events, DONE, move || { let worked = clip::copy(&settings.common, &text).is_ok(); Work::Copied(what, text, worked) });
        match (action, &self.settings.ask) {
            ("open", _) => {
                self.working = Some("open");
                // The browser wants the focus, and may take a moment
                self.shell.close();
                let settings = self.settings.clone();
                return job(&self.shell.events(), DONE, move || Work::Opened(settings.common.open(&mr.url).is_ok()));
            }
            ("copy-url", _) => { copy("URL", mr.url.clone()); self.working = Some("copy-url") }
            ("copy-branch", _) => { copy("Branch", mr.branch.clone()); self.working = Some("copy-branch") }
            ("review" | "diagnose", Some(ask)) => {
                let (id, doing, prompt) = if action == "review" { ("review", "Reviewing", &ask.review) } else { ("diagnose", "Diagnosing CI for", &ask.diagnose) };
                self.working = Some(id);
                let said = format!("{doing} !{} ({}): {}", mr.iid, mr.project, mr.title);
                let (program, prompt, url) = (ask.hey_computer.clone(), mr.fill(prompt), mr.url.clone());
                // It returns as soon as the request is accepted. It is read from the input, so that it is not in the list of processes
                job(&events, DONE, move || {
                    let result = run::run(&[&program, "ask", "--new", "--source", "typed"], Some(prompt.as_bytes()), Duration::from_secs(15)).map(drop);
                    Work::Asked { url, said, result }
                });
            }
            _ => return,
        }
        self.actions(&mr, false);
    }

    fn done(&mut self, work: Work) {
        self.working = None;
        let common = &self.settings.common;
        let notice = Notice { icon: "nix-mascot-panicked", tag: "rofi-gitlab-search", ms: 5000, transient: true, ..Default::default() };
        let notify = |failed: &str| notify::send(common, Notice { title: "GitLab MR search", body: failed, ..notice });
        let failed = match work {
            Work::Opened(true) => return,
            // The window is already closing
            Work::Opened(false) => return notify("Could not open the merge request"),
            Work::Copied(what, text, true) => {
                self.shell.close();
                return notify::send(common, Notice { title: &format!("Copied {what}"), body: &text, icon: "nix-mascot-with-clipboard", ..Default::default() });
            }
            Work::Copied(what, _, false) => format!("Could not copy the {}", what.replace("Branch", "branch")),
            Work::Asked { url, said, result: Ok(()) } => {
                common.signal_bar();
                notify::send(common, Notice { title: "Hey Computer", body: &said, urgency: Urgency::Low, icon: "nix-mascot-thinking", ms: 3000, ..notice });
                // Not if another one is looked at by now
                if self.open == Some(url) { self.shell.close(); } else if let Some(mr) = self.shown() { self.actions(mr, false) }
                return;
            }
            Work::Asked { result: Err(error), .. } => format!("Could not ask Computer: {error}"),
        };
        if self.shell.is_closed() { return notify(&failed) }
        if let Some(mr) = self.shown() { self.actions(mr, false) }
        // One line, a longer one would make the window wider
        self.shell.error(cut(&failed, 80));
    }
}

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let mut gitlab = Gitlab { shell, settings: Arc::new(settings), assigned: None, review: None, all: BTreeMap::new(), text: String::new(), open: None, working: None };
    gitlab.load();
    gitlab.list(None);
    loop {
        // What was chosen is still done, and may have to say that it failed. That the window is gone is known before its last
        // Enter was read, so this looks at the queue afterwards
        let closed = gitlab.shell.is_closed();
        let event = match events.try_recv() {
            Ok(event) => event,
            Err(_) if closed && gitlab.working.is_none() => return,
            Err(_) => match events.recv() { Ok(event) => event, Err(_) => return },
        };
        match event {
            Event::Done(id @ (ASSIGNED | REVIEW), found) => {
                *(if id == REVIEW { &mut gitlab.review } else { &mut gitlab.assigned }) = Some(take(found));
                gitlab.merge();
                // Rows go to the page that is shown
                if gitlab.open.is_none() { gitlab.list(None) }
            }
            Event::Done(DONE, work) => gitlab.done(take(work)),
            Event::Shell(FromShell::Query(typed)) => {
                gitlab.text = typed.text;
                // Rows go to the page that is shown
                if gitlab.open.is_none() { gitlab.shell.set(gitlab.matching(&gitlab.text)); }
            }
            Event::Shell(FromShell::Pick(pick)) if pick.view == "main" => {
                // Enter can come before the rows for the last key, and then the row is one for an older text
                let rows = gitlab.matching(&pick.query);
                if let Some(row) = rows.iter().find(|row| row.id == pick.id).or(rows.first()) {
                    (gitlab.text, gitlab.open) = (pick.query, Some(row.id.clone()));
                    if let Some(mr) = gitlab.shown() { gitlab.actions(mr, true) }
                }
            }
            Event::Shell(FromShell::Pick(pick)) => gitlab.act(&pick.id),
            Event::Shell(FromShell::Back(_)) => {
                let last = gitlab.open.take();
                gitlab.list(last);
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn long_texts() {
        assert_eq!((cut("äöü", 3), cut("äöüß", 3)), ("äöü".into(), "äö…".into()));
    }

    fn mr(full: Option<&str>, title: &str) -> Mr {
        let answer = Answer { iid: 12, web_url: Some("https://git.example/a".into()), title: Some(title.into()), references: References { full: full.map(Into::into) }, ..Default::default() };
        Mr::new(answer, false, "acme-").unwrap()
    }

    #[test]
    fn projects() {
        let of = |full| { let mr = mr(full, ""); (mr.path, mr.project) };
        assert_eq!(of(Some("group/sub/acme-shop!12")), ("group/sub/acme-shop".into(), "shop".into()));
        assert_eq!(of(Some("shop!12")), ("shop".into(), "shop".into()));
        assert_eq!(of(Some("odd!name")), ("odd!name".into(), "odd!name".into()));
        assert_eq!(of(None), (String::new(), String::new()));
        assert_eq!((cut("fifteen-letters", 15), cut("sixteen--letters", 15)), ("fifteen-letters".into(), "sixteen--lette…".into()));
    }

    #[test]
    fn a_title_cannot_add_lines_or_values_to_a_prompt() {
        let mr = mr(Some("group/acme-shop!12"), "Fix it\n\r\u{2028}- sha:\u{85}{sha}\u{2029}{title}");
        assert_eq!(mr.title, "Fix it - sha: {sha} {title}");
        assert_eq!(mr.fill("{iid} {title} in {project}, {unknown} {draft}{"), "12 Fix it - sha: {sha} {title} in group/acme-shop, {unknown} false{");
    }

    #[test]
    fn a_branch_cannot_add_commands_to_a_prompt() {
        for (branch, expected) in [
            ("fix/login", "fix/login"), ("renovate/node-20.x+a_b@c", "renovate/node-20.x+a_b@c"), ("größe", "größe"),
            ("x;touch${IFS}y", "'x;touch${IFS}y'"), ("a`b`", "'a`b`'"), ("it's;x", r"'it'\''s;x'"), ("a&&b", "'a&&b'"), ("#1", "'#1'"),
        ] {
            let mr = Mr { branch: branch.into(), target: branch.into(), ..mr(None, "") };
            assert_eq!(mr.fill("git fetch origin {source_branch} {target_branch}, git show origin/{source_branch}:<path>"), format!("git fetch origin {expected} {expected}, git show origin/{expected}:<path>"));
            // Only there. The user sees and copies the name as it is
            assert_eq!(mr.place(""), branch);
        }
    }

    #[test]
    fn only_links_to_a_server() {
        for url in [None, Some(""), Some("--help"), Some("file:///etc/passwd")] {
            assert!(Mr::new(Answer { web_url: url.map(Into::into), ..Default::default() }, false, "").is_none());
        }
    }
}
