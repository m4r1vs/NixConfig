#![cfg(feature = "calc")]
use menus::{calc::*, common::{prelude::*, test::{Answer, Fakes, Menu, Response, Server, fakes, server}}};
use serde_json::json;
use wayland_shell_protocol::ToShell;

const SHORT: Duration = Duration::from_millis(150);
const PROMPT: &str = "Answer concisely in plain text with no markdown formatting, no code fences, and no preamble, so the result can be copied or typed directly. If the answer is a value, command, formula, or short phrase, output only that. Do not run commands with side effects.\n\nQuestion: ";

/// Wolfram|Alpha, which knows some questions
fn wolfram() -> Server {
    server(|request| {
        let status = |status, body: &str| Response { status, ..body.into() };
        match request.path.split_once("&i=").map_or("", |(_, question)| question) {
            "12%20%2A%207" => "84".into(),
            "84%20%2F%202" => "42".into(),
            "poem" => "two\nlines & <b>more</b> ".into(),
            "slow" => { std::thread::sleep(Duration::from_millis(400)); "late".into() }
            "history%20of%20%C3%A4" => status(501, "No short answer available"),
            "refused" => status(403, "Error 1: Invalid appid"),
            "blank" => " ".into(),
            _ => status(501, "Wolfram|Alpha did not understand your input"),
        }
    })
}

struct Calc { fakes: Fakes, server: Server, menu: Menu }
fn start(computer: bool) -> Calc { start_at(computer, None) }
/// `at`: instead of the fake server
fn start_at(computer: bool, at: Option<&str>) -> Calc {
    let (fakes, server) = (fakes(), wolfram());
    fakes.answer("computer", "ask", r#"{"id": 7, "conversation_id": 3, "text": "It is **blue**.", "denied": []}"#.to_string() + "\n");
    let menu = Menu::start(run, fakes.settings::<Settings>(json!({
        "wolfram": format!("{}/v1/result?appid=TEST&units=metric&i=", at.unwrap_or(&server.url)),
        "hey_computer": computer.then(|| fakes.program("computer")),
        "scope": [fakes.program("scope"), "--"],
    })));
    Calc { fakes, server, menu }
}

impl Calc {
    fn ask(&self, text: &str) { self.menu.act("", "ask", text) }
    fn view(&mut self, what: &str, right: impl Fn(&View) -> bool) -> View {
        self.menu.find(what, |message| match message { ToShell::View(view) if right(&view) => Some(*view), _ => None })
    }
    /// The page with this text, and the ids of its rows
    fn page(&mut self, text: &str) -> (View, Vec<String>) {
        let view = self.view(text, |view| view.body.as_ref().is_some_and(|body| body.text.as_deref() == Some(text)) && !view.busy);
        (view, self.rows())
    }
    fn rows(&mut self) -> Vec<String> {
        self.menu.find("rows", |message| match message { ToShell::Set(rows) => Some(rows.into_iter().map(|row| row.id).collect()), _ => None })
    }
    fn close(&mut self) { self.menu.until("the menu closes", |message| matches!(message, ToShell::Close(_))); self.menu.closed(Reason::Picked) }
    fn error(&mut self) -> String { self.menu.find("an error", |message| match message { ToShell::Error(error) => Some(error.text), _ => None }) }
}
/// Fake programs that have not ended
fn running(fakes: &Fakes) -> Vec<String> {
    let all = std::fs::read_dir("/proc").unwrap().filter_map(|process| std::fs::read_to_string(process.ok()?.path().join("cmdline")).ok());
    all.filter(|command| command.contains(&format!("{}/", fakes.dir().display()))).map(|command| command.replace('\0', " ")).collect()
}
fn body(view: &View) -> (&str, &str, &str) {
    let body = view.body.as_ref().expect("a body");
    let text = |text: &'_ Option<String>| -> &'static str { text.clone().unwrap_or_default().leak() };
    (text(&body.caption), text(&body.text), text(&body.detail))
}

#[test]
fn opens_at_once_with_only_the_field() {
    for (computer, ai) in [(true, "Computer"), (false, "ChatGPT")] {
        let mut calc = start(computer);
        let view = calc.view("the first page", |_| true);
        assert_eq!((view.id.as_str(), view.input, view.busy, view.body.is_none(), view.parent.is_none()), ("main", Input::Query, false, true, true));
        assert_eq!(view.placeholder.as_deref(), Some("Ask a Question…"));
        assert_eq!(view.hint, Some(format!("Wolfram|Alpha first, then {ai} · start with . to ask {ai} directly")));
        assert!(calc.rows().is_empty());
        calc.menu.end();
        assert!(calc.server.requests().is_empty());
    }
}

#[test]
fn an_answer_of_wolfram() {
    let mut calc = start(true);
    calc.ask("12 * 7");
    let view = calc.view("the question", |view| view.id == "q1");
    assert_eq!((view.busy, view.query.as_deref(), body(&view)), (true, Some(""), ("Asking Wolfram|Alpha…", "12 * 7", "")));
    assert_eq!(calc.rows(), [""; 0]);
    let (view, rows) = calc.page("84");
    assert_eq!((view.id.as_str(), view.parent.as_deref(), view.accent, body(&view)), ("q1", Some("main"), Accent::Primary, ("12 * 7", "84", "Wolfram|Alpha")));
    // What was typed while waiting stays
    assert_eq!(view.query, None);
    assert_eq!((view.columns, rows), (3, ["copy", "type-keep", "type-exit"].map(String::from).to_vec()));
    assert_eq!(calc.server.requests()[0].path, "/v1/result?appid=TEST&units=metric&i=12%20%2A%207");
    assert!(calc.fakes.calls("computer").is_empty());

    calc.menu.pick("copy");
    calc.close();
    let notice = &calc.fakes.wait("notify", 1)[0].args;
    assert_eq!(notice, &["-u", "low", "-n", "nix-mascot-with-clipboard", "-t", "2000", "-e", "--", "Copied Result", "84"]);
    calc.fakes.wait("sound", 1);
    assert_eq!(calc.fakes.calls("copy")[0].input, "84");
    calc.menu.end();
}

#[test]
fn copies_every_byte() {
    let mut calc = start(true);
    calc.ask("poem");
    calc.page("two\nlines & <b>more</b> ");
    calc.menu.pick("copy");
    calc.close();
    calc.fakes.wait("notify", 1);
    assert_eq!(calc.fakes.calls("copy")[0].input, "two\nlines & <b>more</b> ");
    calc.menu.end();
}

#[test]
fn a_long_answer_is_cut_in_the_notification() {
    let mut calc = start(true);
    let long = "ä".repeat(130);
    calc.fakes.answer("computer", "ask", json!({"id": 1, "text": long}).to_string());
    calc.ask(". long");
    calc.page(&long);
    calc.menu.pick("copy");
    calc.close();
    assert_eq!(calc.fakes.wait("notify", 1)[0].args[9], "ä".repeat(120) + "…");
    assert_eq!(calc.fakes.calls("copy")[0].input, long);
    calc.menu.end();
}

#[test]
fn a_very_long_answer_is_cut_only_to_look_at_it() {
    // The shell would stand still for seconds with all of it
    for (long, shown) in [("ä".repeat(30_000), "ä".repeat(20_000) + "…"), ("line\n".repeat(5000) + "end", "line\n".repeat(1000).trim_end().to_string() + "…")] {
        let mut calc = start(true);
        calc.fakes.answer("computer", "ask", json!({"id": 1, "text": long}).to_string());
        calc.ask(". long");
        let (view, _) = calc.page(&shown);
        assert_eq!(body(&view).2, "Computer · only the beginning is shown");
        calc.menu.pick("copy");
        calc.close();
        calc.menu.end();
        assert_eq!(calc.fakes.calls("copy")[0].input, long);
    }
}

#[test]
fn no_program_is_left_behind() {
    let mut calc = start(true);
    calc.fakes.answer("computer", "ask", Answer { out: r#"{"text": "late"}"#.into(), wait: 1.0, ..Default::default() });
    calc.ask(". hang");
    calc.view("the question", |view| view.busy);
    calc.fakes.wait("computer", 1);
    calc.menu.closed(Reason::Cancelled);
    assert!(!running(&calc.fakes).is_empty());
    // Its limit ends with this program, so that has to wait
    calc.menu.end();
    assert_eq!(running(&calc.fakes), [""; 0]);
    assert!(calc.fakes.calls("notify").is_empty());
}

#[test]
fn a_failed_copy_is_said_and_the_page_stays() {
    let mut calc = start(true);
    calc.fakes.answer("copy", "", Answer { code: 1, err: "no compositor".into(), ..Default::default() });
    calc.ask("12 * 7");
    calc.page("84");
    calc.menu.pick("type-exit");
    assert_eq!(calc.error(), "Could not copy the answer: no compositor");
    calc.menu.end();
    assert!(calc.fakes.calls("paste").is_empty() && calc.fakes.calls("notify").is_empty());
}

#[test]
fn type_pastes_after_the_window_is_gone() {
    let mut calc = start(true);
    calc.ask("12 * 7");
    calc.page("84");
    calc.menu.pick("type-exit");
    calc.menu.until("the menu closes", |message| matches!(message, ToShell::Close(_)));
    std::thread::sleep(SHORT);
    assert!(calc.fakes.calls("paste").is_empty());
    calc.menu.closed(Reason::Picked);
    calc.fakes.wait("paste", 1);
    assert_eq!(calc.fakes.calls("copy")[0].input, "84");
    calc.menu.end();
    assert!(calc.fakes.calls("notify").is_empty());
}

#[test]
fn continue_goes_on_with_the_answer() {
    let mut calc = start(true);
    calc.ask("12 * 7");
    calc.page("84");
    calc.menu.pick("type-keep");
    let view = calc.view("the answer in the field", |view| view.query.is_some());
    assert_eq!((view.id.as_str(), view.query.as_deref()), ("q1", Some("84 ")));
    // Enter asks now
    assert!(calc.rows().is_empty());
    calc.ask("84 / 2");
    let (view, _) = calc.page("42");
    assert_eq!((view.id.as_str(), view.parent.as_deref()), ("q2", Some("q1")));
    // Back to the first answer with the text that was asked there, and to the question
    calc.menu.back();
    let (view, rows) = calc.page("84");
    assert_eq!((view.query.as_deref(), rows.len()), (Some("84 / 2"), 0));
    calc.menu.query("");
    assert_eq!(calc.page("84").1.len(), 3);
    calc.menu.back();
    let view = calc.view("the first page", |view| view.id == "main");
    assert_eq!(view.query.as_deref(), Some("12 * 7"));
    calc.menu.end();
    assert_eq!(calc.server.requests().len(), 2);
}

#[test]
fn lines_of_an_answer_are_one_line_in_the_field() {
    let mut calc = start(true);
    calc.ask("poem");
    calc.page("two\nlines & <b>more</b> ");
    calc.menu.pick("type-keep");
    assert_eq!(calc.view("the answer in the field", |view| view.query.is_some()).query.as_deref(), Some("two lines & <b>more</b>  "));
    calc.menu.end();
}

#[test]
fn text_is_always_a_question() {
    let mut calc = start(true);
    calc.ask("12 * 7");
    calc.page("84");
    // The rows are away while there is text, and Enter before that is a question as well
    calc.menu.query("co");
    assert!(calc.rows().is_empty());
    calc.menu.query("");
    assert_eq!(calc.rows().len(), 3);
    calc.menu.act("copy", "open", "copy");
    assert_eq!(body(&calc.view("the question", |view| view.id == "q2")), ("Asking Wolfram|Alpha…", "copy", ""));
    calc.menu.end();
    assert!(calc.fakes.calls("copy").is_empty());
}

#[test]
fn typing_asks_nothing() {
    let mut calc = start(true);
    calc.rows();
    for text in ["1", "12", "12 * 7", ". why", "How far"] { calc.menu.query(text) }
    let label = |view: &View| view.other.clone().expect("other").label;
    // It says who will be asked
    assert_eq!(calc.view("a label", |view| label(view) == "Ask Computer").id, "main");
    std::thread::sleep(SHORT);
    calc.menu.end();
    assert!(calc.server.requests().is_empty() && calc.fakes.calls("computer").is_empty());
}

#[test]
fn nothing_is_no_question() {
    let mut calc = start(true);
    calc.menu.until("all of the page", |message| matches!(message, ToShell::Set(_)));
    for text in ["", " ", ". ", ".", ".  "] { calc.ask(text) }
    assert_eq!(calc.menu.next(SHORT), None);
    calc.menu.end();
    assert!(calc.server.requests().is_empty() && calc.fakes.calls("computer").is_empty());
}

#[test]
fn computer_is_asked_directly() {
    let mut calc = start(true);
    for (n, (typed, question)) in [(".   what is #1?", "what is #1?"), ("How far?", "How far?"), ("how far?", "how far?"), ("paste a\"b", "paste a\"b"), ("Paste it", "Paste it")].into_iter().enumerate() {
        calc.ask(typed);
        let view = calc.view("the question", |view| view.id == format!("q{}", n + 1));
        assert_eq!((view.busy, body(&view)), (true, ("Asking Computer…", question, "")));
        let (view, rows) = calc.page("It is **blue**.");
        assert_eq!((view.accent, view.columns, body(&view)), (Accent::Tertiary, 2, (question, "It is **blue**.", "Computer")));
        assert_eq!(rows, ["copy", "type-keep", "type-exit", "open-viewer"]);
        let call = &calc.fakes.calls("computer")[n];
        assert_eq!(call.args, ["ask", "--profile", "fast", "--new", "--print", "--json", "--source", "typed"]);
        assert_eq!(call.input, format!("{PROMPT}{question}"));
    }
    assert!(calc.server.requests().is_empty());
    calc.menu.pick("open-viewer");
    calc.close();
    assert_eq!(calc.fakes.wait("scope", 1)[0].args, ["--", &calc.fakes.program("computer"), "view", "--turn-id", "7"]);
    calc.menu.end();
}

#[test]
fn these_are_for_wolfram() {
    let mut calc = start(true);
    for (n, text) in [".5 + 3", "however", "howto"].into_iter().enumerate() {
        calc.ask(text);
        assert_eq!(body(&calc.view("the question", |view| view.id == format!("q{}", n + 1))).0, "Asking Wolfram|Alpha…");
    }
    calc.menu.end();
}

#[test]
fn a_conversation_without_a_number_is_the_last_one() {
    let mut calc = start(true);
    calc.fakes.answer("computer", "ask", r#"{"text": "yes"}"#);
    calc.ask(". is it?");
    calc.page("yes");
    calc.fakes.answer("scope", "", Answer { code: 1, ..Default::default() });
    calc.menu.pick("open-viewer");
    calc.close();
    assert_eq!(calc.fakes.wait("scope", 1)[0].args[2..], ["last", "--open"]);
    // The window is gone, so a notification says that it failed
    assert!(calc.fakes.wait("notify", 1)[0].args.contains(&"Could not open Hey Computer".into()));
    calc.menu.end();
}

#[test]
fn computer_after_wolfram() {
    for (question, trouble) in [("what?", None), ("blank", None), ("refused", Some("Wolfram|Alpha did not take the question (error 403)"))] {
        let mut calc = start(true);
        calc.ask(question);
        if let Some(trouble) = trouble { assert_eq!(calc.error(), trouble) }
        let view = calc.view("the second try", |view| body_caption(view) == "Asking Computer…");
        assert!(view.busy);
        if trouble.is_some() { assert_eq!(calc.error(), "") }
        let (view, _) = calc.page("It is **blue**.");
        assert_eq!((view.id.as_str(), body(&view).2), ("q1", trouble.map_or("Computer".into(), |trouble| format!("Computer · {trouble}")).as_str()));
        calc.menu.end();
    }
}
fn body_caption(view: &View) -> &str { view.body.as_ref().and_then(|body| body.caption.as_deref()).unwrap_or_default() }

#[test]
fn offline() {
    // Nobody listens on port 1
    let mut calc = start_at(true, Some("http://127.0.0.1:1"));
    calc.fakes.answer("computer", "ask", Answer { code: 1, err: "hey-computer: the server is out of reach\n".into(), ..Default::default() });
    calc.ask("12 * 7");
    assert!(calc.error().starts_with("Could not reach Wolfram|Alpha: "));
    let view = calc.view("the page of the failure", |view| view.accent == Accent::Off);
    let (_, text, why) = body(&view);
    assert_eq!(text, "12 * 7");
    assert!(why.starts_with("The server is out of reach · Could not reach Wolfram|Alpha: "), "{why}");
    let rows = calc.rows();
    assert_eq!(calc.error(), "Computer is unavailable");
    assert_eq!(rows, ["open-chatgpt"]);
    // Another question works here too
    calc.ask("again");
    calc.view("the question", |view| view.id == "q2");
    // And says it again when it comes back
    calc.menu.back();
    calc.view("the page of the failure", |view| view.id == "q1");
    calc.menu.until("the error", |message| matches!(message, ToShell::Error(error) if error.text == "Computer is unavailable"));
    calc.menu.end();
}

#[test]
fn chatgpt_if_computer_has_no_answer() {
    for answer in ["", "{}", r#"{"id": 1, "text": " \n"}"#, "no JSON"] {
        let mut calc = start(true);
        calc.fakes.answer("computer", "ask", answer);
        calc.ask(". a & b");
        calc.view("the page of the failure", |view| view.accent == Accent::Off);
        assert_eq!(calc.error(), "Computer is unavailable");
        calc.menu.pick("open-chatgpt");
        calc.close();
        assert_eq!(calc.fakes.wait("open", 1)[0].args, ["https://chatgpt.com/?q=a%20%26%20b"]);
        calc.menu.end();
        assert!(calc.fakes.calls("notify").is_empty());
    }
}

#[test]
fn no_short_answer_opens_the_website() {
    for computer in [true, false] {
        let mut calc = start(computer);
        calc.ask("history of ä");
        calc.close();
        assert_eq!(calc.fakes.wait("open", 1)[0].args, ["https://wolframalpha.com/input?i=history%20of%20%C3%A4"]);
        assert_eq!(calc.fakes.wait("notify", 1)[0].args, ["-u", "low", "-n", "nix-mascot-thinking", "-t", "2000", "-e", "--", "No Short Answer", "I'm opening the website for you…"]);
        calc.menu.end();
        assert!(calc.fakes.calls("computer").is_empty());
    }
}

#[test]
fn chatgpt_without_computer() {
    for typed in ["-what?", ". -what?"] {
        let mut calc = start(false);
        calc.ask(typed);
        calc.close();
        assert_eq!(calc.fakes.wait("open", 1)[0].args, ["https://chatgpt.com/?q=-what%3F"]);
        assert_eq!(calc.fakes.wait("notify", 1)[0].args[7..], ["--", "Asking OpenAI…", "-what?"]);
        calc.menu.end();
    }
    // It is not known whether Wolfram|Alpha has an answer
    let mut calc = start(false);
    calc.ask("refused");
    let view = calc.view("the page of the failure", |view| view.accent == Accent::Off);
    assert_eq!(body(&view).2, "Wolfram|Alpha did not take the question (error 403)");
    assert_eq!((calc.rows(), calc.error().as_str()), (vec!["open-chatgpt".to_string()], "Wolfram|Alpha is unavailable"));
    calc.menu.end();
    assert!(calc.fakes.calls("open").is_empty());
}

#[test]
fn nothing_happens_after_esc() {
    for question in ["history of ä", "what?"] {
        let calc = start(true);
        calc.ask(question);
        calc.menu.closed(Reason::Cancelled);
        calc.menu.end();
        std::thread::sleep(SHORT);
        assert!(["open", "notify", "computer"].iter().all(|program| calc.fakes.calls(program).is_empty()));
    }
}

#[test]
fn the_newest_question_counts() {
    let mut calc = start(true);
    calc.ask("slow");
    calc.view("the first question", |view| view.id == "q1");
    calc.ask("12 * 7");
    let (view, _) = calc.page("84");
    // It took the place of the one without an answer
    assert_eq!((view.id.as_str(), view.parent.as_deref()), ("q2", Some("main")));
    std::thread::sleep(Duration::from_millis(500));
    calc.menu.end();

    // Nobody waits for this one any more, so Computer is not asked
    let mut calc = start(true);
    calc.ask("what?");
    calc.menu.back();
    calc.view("the first page", |view| view.id == "main" && view.query.as_deref() == Some("what?"));
    std::thread::sleep(SHORT);
    calc.menu.end();
    assert!(calc.fakes.calls("computer").is_empty());
}
