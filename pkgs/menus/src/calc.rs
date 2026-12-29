//! Questions to Wolfram|Alpha, and to Computer if that has no answer or the question starts with `.` (or How, how,
//! paste, Paste). Without Computer, ChatGPT opens instead.
//!
//! Each question is a page, and the one before is behind it. Only the newest question counts: an answer for a
//! page that is not shown any more is thrown away, and Computer is only asked for one that is. Nothing is asked
//! while typing, as each question is a request to someone else.
use crate::common::{clip, http, notify, prelude::*, run};
use std::collections::BTreeMap;

const WEBSITE: &str = "https://wolframalpha.com/input?i=";
const CHATGPT: &str = "https://chatgpt.com/?q=";
/// These are for Computer, the first one without the dot
const FOR_COMPUTER: [&str; 5] = [". ", "How ", "how ", "paste ", "Paste "];
const PROMPT: &str = "Answer concisely in plain text with no markdown formatting, no code fences, and no preamble, so the result can be copied or typed directly. If the answer is a value, command, formula, or short phrase, output only that. Do not run commands with side effects.";
/// Characters and lines of an answer that are shown. The shell stands still while it lays out a text, a third of a
/// second for this much and several for ten times of it
const SHOWN: (usize, usize) = (20_000, 1_000);

#[derive(Deserialize)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
    /// The address of the short answers, up to the question
    pub wolfram: String,
    /// `null` on a host without it
    pub hey_computer: Option<String>,
    /// Comes before a program with a window, so that it does not belong to the service of the shell
    pub scope: Vec<String>,
}

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let mut menu = Menu { shell, settings, jobs: 0, closed: false, pages: BTreeMap::new(), last: 0, current: 0, typed: String::new(), first: String::new(), then: None };
    menu.show(None);
    for event in events {
        match event {
            Event::Shell(FromShell::Query(text)) if text.view == name(menu.current) => menu.typed(text.text),
            Event::Shell(FromShell::Pick(pick)) if !pick.query.trim().is_empty() => menu.ask(&pick.query),
            Event::Shell(FromShell::Pick(pick)) if pick.view == name(menu.current) => menu.act(&pick.id),
            Event::Shell(FromShell::Back(_)) => menu.back(),
            Event::Shell(FromShell::Closed(closed)) => {
                menu.closed = true;
                if closed.reason == Reason::Picked && let Some(then) = menu.then.take() { menu.after(then) }
            }
            // Nobody waits for it any more after the window is gone
            Event::Done(page, found) => { menu.jobs -= 1; if !menu.closed { menu.found(page, take(found)) } }
            _ => {}
        }
        // The limit of a program that hangs ends with us
        if menu.closed && menu.jobs == 0 { return }
    }
}

/// The id of a page. 0 is the first one, without a question
fn name(page: u64) -> String { if page == 0 { "main".into() } else { format!("q{page}") } }

struct Menu {
    shell: Shell,
    settings: Settings,
    /// How many are not done
    jobs: usize,
    closed: bool,
    pages: BTreeMap<u64, Page>,
    last: u64,
    current: u64,
    /// What is in the field, as far as we know
    typed: String,
    /// The text that the first page was left with
    first: String,
    then: Option<Then>,
}

struct Page {
    parent: u64,
    /// Without the dot for Computer
    question: String,
    state: Asked,
    /// Why Wolfram|Alpha was no help, if it is not that it had no answer
    trouble: Option<String>,
    /// The text that the page was left with
    left: String,
}
enum Asked {
    Wolfram,
    Computer,
    /// `turn`: of Computer, `None` for an answer of Wolfram|Alpha
    Answer { text: String, turn: Option<Turn> },
    Failed(String),
}
/// To open the conversation. Without a number it is the last one
type Turn = Option<u64>;

/// What a job came back with
enum Found {
    Wolfram(Wolfram),
    Computer(Result<(String, Turn), String>),
    Copied(Then, Result<(), RunError>),
}
#[derive(Debug, PartialEq)]
enum Wolfram { Answer(String), Website, Nothing, Broken(String) }

/// What to do as soon as the window is gone
enum Then { Copied(String), Paste, Conversation(Turn), Website(String), Chatgpt { question: String, say: bool } }

impl Menu {
    fn ai(&self) -> &'static str { if self.settings.hey_computer.is_some() { "Computer" } else { "ChatGPT" } }

    fn job(&mut self, work: impl FnOnce() -> Found + Send + 'static) {
        self.jobs += 1;
        job(&self.shell.events(), self.current, work);
    }

    // ---- What is shown

    /// `text`: what to put into the field, else it stays
    fn show(&self, text: Option<String>) {
        let ai = self.ai();
        let page = self.pages.get(&self.current);
        let mut view = View {
            id: name(self.current),
            parent: page.map(|page| name(page.parent)),
            input: Input::Query,
            query: text,
            placeholder: Some("Ask a Question…".into()),
            hint: Some(format!("Wolfram|Alpha first, then {ai} · start with . to ask {ai} directly")),
            icon: Icon::name("calculator"),
            // Enter sends nothing on a page without a row and without this
            other: Some(Other::new("ask", &format!("Ask {}", if for_computer(&self.typed) { ai } else { "Wolfram|Alpha" }), When::Nomatch)),
            ..Default::default()
        };
        let mut rows = vec![];
        if let Some(page) = page {
            let mut body = Body { caption: Some(line(&page.question)), ..Default::default() };
            match &page.state {
                Asked::Wolfram | Asked::Computer => {
                    let computer = matches!(page.state, Asked::Computer);
                    if computer { view.accent = Accent::Tertiary }
                    view.busy = true;
                    body.caption = Some(format!("Asking {}…", if computer { ai } else { "Wolfram|Alpha" }));
                    body.text = Some(beginning(&page.question));
                }
                Asked::Answer { text, turn } => {
                    view.columns = 3;
                    body.text = Some(beginning(text));
                    rows = vec![row("copy", "copy", "Copy", "To the clipboard"), row("type-keep", "continue", "Continue", "With this answer"), row("type-exit", "type", "Type", "And close")];
                    if turn.is_some() {
                        (view.accent, view.columns) = (Accent::Tertiary, 2);
                        rows.push(row("open-viewer", "window", "Open in Hey Computer", ""));
                    }
                    let source = if turn.is_some() { ai } else { "Wolfram|Alpha" };
                    let cut = (body.text.as_ref() != Some(text)).then_some("only the beginning is shown");
                    body.detail = Some([Some(source), page.trouble.as_deref(), cut].into_iter().flatten().collect::<Vec<_>>().join(" · "));
                }
                Asked::Failed(why) => {
                    view.accent = Accent::Off;
                    body.text = Some(format!("{} is unavailable", if self.settings.hey_computer.is_some() { ai } else { "Wolfram|Alpha" }));
                    body.detail = Some(why.clone()).filter(|why| !why.is_empty());
                    rows = vec![row("open-chatgpt", "web", "Open in ChatGPT", "With the same question")];
                }
            }
            view.body = Some(body);
        }
        // Enter is for the text then, whatever it is
        if !self.typed.trim().is_empty() { rows.clear() }
        let done = !view.busy;
        self.shell.view(view);
        self.shell.set(rows);
        // Without it, the first page has an empty bar where the rows would be
        if done { self.shell.done(); }
    }

    /// Only what Enter does changes with the text
    fn typed(&mut self, text: String) {
        let look = |text: &str| (text.trim().is_empty(), for_computer(text));
        let before = look(&self.typed);
        self.typed = text;
        if look(&self.typed) != before { self.show(None) }
    }

    // ---- What the user does

    fn ask(&mut self, typed: &str) {
        let text = typed.trim();
        if text.is_empty() || text == "." { return }
        let question = text.strip_prefix(". ").map_or(text, str::trim_start).to_string();
        // A new question takes the place of one without an answer
        let parent = match self.pages.get(&self.current) {
            Some(page) if matches!(page.state, Asked::Wolfram | Asked::Computer) => { let parent = page.parent; self.pages.remove(&self.current); parent }
            _ => self.current,
        };
        self.left(parent, typed);
        self.last += 1;
        self.current = self.last;
        self.typed.clear();
        let direct = for_computer(text);
        self.pages.insert(self.current, Page { parent, question, state: if direct { Asked::Computer } else { Asked::Wolfram }, trouble: None, left: String::new() });
        if direct { return self.ask_computer() }
        self.show(Some(String::new()));
        let (common, url) = (self.settings.common.clone(), format!("{}{}", self.settings.wolfram, http::encode(text)));
        self.job(move || Found::Wolfram(wolfram(&common, &url)));
    }

    fn ask_computer(&mut self) {
        let Some(page) = self.pages.get_mut(&self.current) else { return };
        let Some(program) = self.settings.hey_computer.clone() else {
            self.then = Some(Then::Chatgpt { question: page.question.clone(), say: true });
            self.shell.close();
            return;
        };
        page.state = Asked::Computer;
        let (question, trouble) = (page.question.clone(), page.trouble.clone());
        // Before the page, as an error also says that nothing is worked on any more
        if let Some(trouble) = trouble { self.shell.error(trouble); }
        self.show(None);
        self.job(move || Found::Computer(computer(&program, &question)));
    }

    fn act(&mut self, id: &str) {
        let Some(page) = self.pages.get(&self.current) else { return };
        match (id, &page.state) {
            ("copy", Asked::Answer { text, .. }) => self.copy(text.clone(), Then::Copied(text.clone())),
            ("type-exit", Asked::Answer { text, .. }) => self.copy(text.clone(), Then::Paste),
            ("type-keep", Asked::Answer { text, .. }) => {
                self.typed = format!("{} ", text.replace(['\r', '\n'], " "));
                self.show(Some(self.typed.clone()));
            }
            ("open-viewer", Asked::Answer { turn: Some(turn), .. }) => { self.then = Some(Then::Conversation(*turn)); self.shell.close(); }
            ("open-chatgpt", Asked::Failed(_)) => { self.then = Some(Then::Chatgpt { question: page.question.clone(), say: false }); self.shell.close(); }
            _ => {}
        }
    }

    fn copy(&mut self, text: String, then: Then) {
        let common = self.settings.common.clone();
        self.job(move || Found::Copied(then, clip::copy(&common, &text)));
    }

    /// To the page before, with the text that was asked from there
    fn back(&mut self) {
        let Some(page) = self.pages.remove(&self.current) else { return };
        self.current = page.parent;
        self.typed = self.pages.get(&self.current).map_or(&self.first, |page| &page.left).clone();
        self.show(Some(self.typed.clone()));
    }
    fn left(&mut self, page: u64, with: &str) { *self.pages.get_mut(&page).map_or(&mut self.first, |page| &mut page.left) = with.into() }

    // ---- What comes back

    fn found(&mut self, page: u64, found: Found) {
        // Another question took its place
        if page != self.current { return }
        let Some(asked) = self.pages.get_mut(&page) else { return };
        match found {
            Found::Wolfram(Wolfram::Answer(text)) => asked.state = Asked::Answer { text, turn: None },
            Found::Wolfram(Wolfram::Website) => {
                self.then = Some(Then::Website(asked.question.clone()));
                self.shell.close();
                return;
            }
            Found::Wolfram(Wolfram::Nothing) => return self.ask_computer(),
            Found::Wolfram(Wolfram::Broken(why)) => {
                asked.trouble = Some(why.clone());
                if self.settings.hey_computer.is_some() { return self.ask_computer() }
                // ChatGPT is a page in the browser, which would not open either if we are offline
                asked.state = Asked::Failed(String::new());
                self.show(None);
                self.shell.error(why);
                return;
            }
            Found::Computer(Ok((text, turn))) => {
                asked.state = Asked::Answer { text, turn: Some(turn) };
                // It is below the answer now
                if asked.trouble.is_some() { self.shell.error(""); }
            }
            Found::Computer(Err(why)) => asked.state = Asked::Failed(why),
            Found::Copied(then, Ok(())) => { self.then = Some(then); self.shell.close(); return }
            Found::Copied(_, Err(error)) => { self.shell.error(format!("Could not copy the answer: {error}")); return }
        }
        self.show(None);
    }

    /// The window is gone
    fn after(&self, then: Then) {
        let common = &self.settings.common;
        let say = |icon, title, body: &str| notify::send(common, Notice { title, body, urgency: Urgency::Low, icon, ms: 2000, transient: true, ..Default::default() });
        let failed = |title, error: RunError| notify::send(common, Notice { title, body: &error.to_string(), icon: "nix-mascot-confused", ..Default::default() });
        let open = |url: &str, question: &str| if let Err(error) = common.open(&format!("{url}{}", http::encode(question))) { failed("Could not open the website", error) };
        match then {
            Then::Copied(text) => {
                let short: String = text.chars().take(120).collect();
                say("nix-mascot-with-clipboard", "Copied Result", &if short.len() < text.len() { short + "…" } else { short });
                common.play();
            }
            Then::Paste => if let Err(error) = clip::paste(common) { failed("Could not type the answer", error) },
            Then::Website(question) => {
                say("nix-mascot-thinking", "No Short Answer", "I'm opening the website for you...");
                open(WEBSITE, &question);
            }
            Then::Chatgpt { question, say: loud } => {
                if loud { say("nix-mascot-thinking", "Asking OpenAI...", &question) }
                open(CHATGPT, &question);
            }
            Then::Conversation(turn) => {
                let view = match turn { Some(turn) => vec!["view".into(), "--turn-id".into(), turn.to_string()], None => vec!["last".into(), "--open".into()] };
                let argv = run::argv(&self.settings.scope, self.settings.hey_computer.iter().chain(&view));
                if let Err(error) = run::detached_for(&argv, Duration::from_secs(2)) { failed("Could not open Hey Computer", error) }
            }
        }
    }
}

fn row(id: &str, icon: &str, title: &str, hint: &str) -> Row { Row { icon: Icon::name(icon), hint: Some(hint.into()).filter(|hint: &String| !hint.is_empty()), ..Row::new(id, title) } }
/// On one line
fn line(text: &str) -> String { text.split_whitespace().collect::<Vec<_>>().join(" ") }
/// Programs begin their errors in lower case
fn sentence(text: &str) -> String { let mut c = text.chars(); c.next().map_or(String::new(), |first| first.to_uppercase().chain(c).collect()) }
/// With `…` if there is more
fn beginning(text: &str) -> String {
    let mut ends = 0;
    for (n, (at, c)) in text.char_indices().enumerate() {
        if n == SHOWN.0 || ends == SHOWN.1 { return text[..at].trim_end().to_string() + "…" }
        if matches!(c, '\n' | '\r' | '\u{2029}') { ends += 1 }
    }
    text.into()
}
fn for_computer(text: &str) -> bool { FOR_COMPUTER.iter().any(|start| text.trim_start().starts_with(start)) }

fn wolfram(common: &Common, url: &str) -> Wolfram {
    let reply = match http::get(common, http::Request { url, limit: Duration::from_secs(6), ..Default::default() }) {
        Ok(reply) => reply,
        Err(RunError::Timeout) => return Wolfram::Broken("Wolfram|Alpha did not answer in time".into()),
        Err(error) => return Wolfram::Broken(format!("Could not reach Wolfram|Alpha: {error}")),
    };
    match reply.status {
        200 if !reply.body.trim().is_empty() => Wolfram::Answer(reply.body),
        // It has something on its website, only not in one line
        501 if reply.body.contains("No short answer available") => Wolfram::Website,
        // It did not understand the question
        200 | 501 => Wolfram::Nothing,
        status => Wolfram::Broken(format!("Wolfram|Alpha did not take the question (error {status})")),
    }
}

/// The answer, and the number of the conversation from the same reply
fn computer(program: &str, question: &str) -> Result<(String, Turn), String> {
    #[derive(Deserialize)]
    struct Answer { id: Option<u64>, #[serde(default)] text: String }
    let prompt = format!("{PROMPT}\n\nQuestion: {question}");
    let output = run::run(&[program, "ask", "--profile", "fast", "--new", "--print", "--json", "--source", "typed"], Some(prompt.as_bytes()), Duration::from_secs(30))
        .map_err(|error| sentence(error.to_string().trim_start_matches("hey-computer: ")))?;
    match serde_json::from_str::<Answer>(output.stdout.trim()) {
        Ok(answer) if !answer.text.trim().is_empty() => Ok((answer.text.trim_end_matches('\n').into(), answer.id)),
        Ok(_) => Err("It did not say anything".into()),
        Err(_) => Err("Its answer could not be read".into()),
    }
}
