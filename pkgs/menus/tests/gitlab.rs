#![cfg(feature = "gitlab")]
use menus::{common::test::{Answer, Fakes, Menu, Request, Response, Server, fakes, server}, gitlab::*};
use std::{fs, time::{Duration, Instant}};
use wayland_shell_protocol::{Input, Reason, Row, State, ToShell, View};

const ASSIGNED: &str = include_str!("fixtures/gitlab/assigned.json");
const REVIEW: &str = include_str!("fixtures/gitlab/review.json");
const SHOP: &str = "https://git.example/acme/acme-shop/-/merge_requests/";

fn answers(assigned: Response, review: Response) -> Server {
    server(move |request| if request.path.contains("assignee_username=") { assigned.clone() } else { review.clone() })
}
fn failed(status: u16) -> Response { Response { status, ..r#"{"message": "no"}"#.into() } }

fn start(fakes: &Fakes, server: &Server, own: serde_json::Value) -> Menu {
    let token = fakes.dir().join("token");
    if !token.exists() { fs::write(&token, "glpat-hidden\r\n").unwrap() }
    let mut all = serde_json::json!({
        "url": format!("{}/", server.url), "username": "me & you", "token_file": token, "project_prefix": "acme-",
        "ask": {"hey_computer": fakes.program("hey-computer"), "review": "Review !{iid} in {project}: {title}\n- sha: {sha}\n- draft: {draft}\n", "diagnose": "Diagnose {url} of {author} from {source_branch} to {target_branch}, {project_id} {project_path} {iid}\n"},
    });
    all.as_object_mut().unwrap().extend(own.as_object().unwrap().clone());
    Menu::start(run, fakes.settings::<Settings>(all))
}
fn view(menu: &mut Menu) -> View { menu.find("a view", |message| match message { ToShell::View(view) => Some(*view), _ => None }) }
fn rows(menu: &mut Menu) -> Vec<Row> { menu.find("rows", |message| match message { ToShell::Set(rows) => Some(rows), _ => None }) }
fn error(menu: &mut Menu) -> String { menu.find("an error", |message| match message { ToShell::Error(error) => Some(error.text), _ => None }) }
fn close(menu: &mut Menu) { menu.until("the menu closes", |message| matches!(message, ToShell::Close(_))); }
/// The page when both lists are there
fn whole(menu: &mut Menu) -> (View, Vec<Row>) {
    let mut last = vec![];
    loop {
        match menu.next(Duration::from_secs(5)).expect("a list") {
            ToShell::Set(rows) => last = rows,
            ToShell::View(view) if !view.busy => return (*view, last),
            _ => {}
        }
    }
}
/// Opens the actions of one
fn choose(menu: &mut Menu, url: &str) -> (View, Vec<Row>) {
    whole(menu);
    menu.pick(url);
    (view(menu), rows(menu))
}

#[test]
fn the_list() {
    let (fakes, server) = (fakes(), answers(ASSIGNED.into(), REVIEW.into()));
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    let first = view(&mut menu);
    assert!(first.busy);
    assert_eq!(first.placeholder.as_deref(), Some("Search GitLab MRs…"));
    let (page, rows) = whole(&mut menu);
    let shown: Vec<_> = rows.iter().map(|row| (row.title.as_str(), row.subtitle.as_deref().unwrap(), row.icon.as_ref().unwrap().name.as_deref().unwrap(), row.hint.as_deref(), row.state.as_slice())).collect();
    // By the URL as text, and one of which the user is both waits for the review
    assert_eq!(shown, [
        ("!10 Fix the login & <b>logout</b>", "shop  ·  fix/login", "review", None, &[State::Active][..]),
        ("!9 Show prices in the cart", "shop  ·  cart-prices", "assigned", None, &[]),
        ("!77 New search index", "backend  ·  search-index", "review", None, &[State::Active]),
        ("!78 Unfinished", "backend  ·  later", "review", Some("Draft"), &[State::Quiet]),
        ("!3 Try another font", "very-long-proj…  ·  font", "assigned", Some("Draft"), &[State::Quiet]),
    ]);
    // Found by all of the name
    assert_eq!(rows[4].keywords.as_deref(), Some("very-long-project-name font"));
    assert_eq!(page.empty.as_deref(), Some("No merge request with this text"));
    menu.end();

    let requests = server.requests();
    let mut paths: Vec<_> = requests.iter().map(|request| request.path.as_str()).collect();
    paths.sort();
    let path = |who: &str| format!("/api/v4/merge_requests?state=opened&scope=all&per_page=50&{who}_username=me%20%26%20you");
    assert_eq!(paths, [path("assignee"), path("reviewer")]);
    assert!(requests.iter().all(|request| request.headers["private-token"] == "glpat-hidden"));
}

#[test]
fn only_whole_words_are_found() {
    let ids = |rows: &[Row]| rows.iter().map(|row| row.title.split(' ').next().unwrap().to_string()).collect::<Vec<_>>();
    // `search` is in it, one letter here and one there, and its URL comes first
    let long = r#"[{"iid": 11, "title": "Some very long title that a person of our branch had written", "web_url": "https://git.example/a", "source_branch": "long"}]"#;
    let (fakes, server) = (fakes(), answers(long.into(), REVIEW.into()));
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    let first = view(&mut menu);
    assert_eq!((first.input, first.query), (Input::Query, None));
    let (page, all) = whole(&mut menu);
    assert_eq!((ids(&all), page.empty.as_deref()), (vec!["!11".to_string(), "!10".into(), "!77".into(), "!78".into()], Some("No merge request with this text")));
    for (text, expected) in [("Search", vec!["!77"]), ("index new", vec!["!77"]), ("!78", vec!["!78"]), ("backend", vec!["!77", "!78"]), ("fix/login", vec!["!10"]), ("srch", vec![]), ("search zebra", vec![]), ("", vec!["!11", "!10", "!77", "!78"])] {
        menu.query(text);
        assert_eq!(ids(&rows(&mut menu)), expected, "{text}");
    }
    // Enter without a match, and Enter before the rows for the last key
    menu.act("https://git.example/a", "", "srch");
    menu.act("https://git.example/a", "", "search");
    let page = view(&mut menu);
    assert_eq!((page.body.unwrap().text.as_deref(), page.query.as_deref()), (Some("!77 New search index"), Some("")));
    rows(&mut menu);
    // The text is there again, and it is that of the rows
    menu.back();
    let page = view(&mut menu);
    assert_eq!((page.id.as_str(), page.query.as_deref()), ("main", Some("search")));
    assert_eq!(ids(&rows(&mut menu)), ["!77"]);
    // Only once, or it would replace what is typed next
    assert_eq!(view(&mut menu).query, None);
    menu.end();
}

#[test]
fn a_search_before_all_are_there() {
    let fakes = fakes();
    let server = server(|request| if request.path.contains("assignee") { ASSIGNED.into() } else { std::thread::sleep(Duration::from_millis(300)); REVIEW.into() });
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    menu.query("index");
    let (page, rows) = whole(&mut menu);
    assert_eq!((page.query, rows.len(), rows[0].title.as_str()), (None, 1, "!77 New search index"));
    menu.end();
}

#[test]
fn all_pages_are_read() {
    let one = |iid: u32| format!(r#"[{{"iid": {iid}, "title": "T", "web_url": "https://git.example/{iid}"}}]"#);
    let page = |request: &Request| request.path.split_once("&page=").map_or(1, |(_, page)| page.parse().unwrap());
    let next = move |request: &Request, last: u32| Response { headers: vec![("X-Next-Page".into(), if page(request) < last { (page(request) + 1).to_string() } else { String::new() })], ..one(page(request)).as_str().into() };
    let (fakes, server) = (fakes(), server(move |request| if request.path.contains("assignee") { next(request, 3) } else { "[]".into() }));
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    assert_eq!(whole(&mut menu).1.iter().map(|row| row.title.as_str()).collect::<Vec<_>>(), ["!1 T", "!2 T", "!3 T"]);
    menu.end();

    // One that always names the same page, and one that fails on the second
    for (status, expected) in [(200, None), (500, Some("Some merge requests are missing: GitLab is not reachable"))] {
        let server = crate::server(move |request| {
            if !request.path.contains("assignee") { return "[]".into() }
            Response { status: if page(request) == 2 { status } else { 200 }, headers: vec![("X-Next-Page".into(), "2".into())], ..one(1).as_str().into() }
        });
        let mut menu = start(&fakes, &server, serde_json::json!({}));
        assert_eq!(whole(&mut menu).1.len(), 1);
        if let Some(expected) = expected { assert_eq!(error(&mut menu), expected) }
        menu.end();
        assert_eq!(server.requests().len(), 3);
    }
}

#[test]
fn nothing_and_failures() {
    let fakes = fakes();
    let mut menu = start(&fakes, &answers("[]".into(), "[]".into()), serde_json::json!({}));
    let (page, rows) = whole(&mut menu);
    assert_eq!((page.empty.as_deref(), rows.len()), (Some("Nothing assigned to you and no review requested"), 0));
    assert_eq!(menu.next(Duration::from_millis(50)), None);
    menu.end();
    for (assigned, review, expected) in [
        (failed(500), failed(500), "GitLab is not reachable"),
        (failed(500), "[]".into(), "GitLab is not reachable"),
        ("<html>".into(), "[]".into(), "GitLab is not reachable"),
        (failed(401), failed(500), "GitLab does not accept the token"),
        (failed(403), failed(403), "GitLab does not accept the token"),
        (ASSIGNED.into(), failed(500), "Some merge requests are missing: GitLab is not reachable"),
        (failed(401), REVIEW.into(), "Some merge requests are missing: GitLab does not accept the token"),
    ] {
        let mut menu = start(&fakes, &answers(assigned, review), serde_json::json!({}));
        assert_eq!(error(&mut menu), expected);
        // Not that there is nothing
        assert!(!menu.log().last().unwrap().contains("Nothing assigned"));
        menu.end();
    }
    let mut menu = start(&fakes, &answers("[]".into(), "[]".into()), serde_json::json!({"url": "http://127.0.0.1:1"}));
    assert_eq!(error(&mut menu), "GitLab is not reachable");
    menu.end();
    assert!(fakes.calls("notify").is_empty());
}

#[test]
fn the_token() {
    let (fakes, server) = (fakes(), answers("[]".into(), "[]".into()));
    let missing = fakes.dir().join("nothing").to_str().unwrap().to_string();
    let mut menu = start(&fakes, &server, serde_json::json!({"token_file": missing}));
    assert_eq!(error(&mut menu), format!("Missing PAT file: {missing}"));
    menu.end();
    fs::write(fakes.dir().join("token"), "\n").unwrap();
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    assert_eq!(error(&mut menu), "The GitLab token file is empty");
    menu.end();
    assert!(server.requests().is_empty());

    // It is not in anything that is shown or started
    fs::write(fakes.dir().join("token"), "glpat-hidden").unwrap();
    let mut menu = start(&fakes, &answers(ASSIGNED.into(), failed(401)), serde_json::json!({}));
    choose(&mut menu, &format!("{SHOP}9"));
    menu.pick("review");
    close(&mut menu);
    assert!(!menu.log().concat().contains("hidden"));
    menu.end();
    assert!(!format!("{:?} {:?}", fakes.calls("hey-computer"), fakes.wait("notify", 1)).contains("hidden"));
}

#[test]
fn the_actions_of_one() {
    let (fakes, server) = (fakes(), answers(ASSIGNED.into(), REVIEW.into()));
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    let (page, rows) = choose(&mut menu, &format!("{SHOP}10"));
    assert_eq!((page.placeholder.as_deref(), page.parent.as_deref(), page.busy), (Some("Select an Action…"), Some("main"), false));
    assert_eq!((page.select.as_deref(), page.query.as_deref()), (Some("open"), Some("")));
    let body = page.body.unwrap();
    assert_eq!((body.text.as_deref(), body.detail.as_deref(), body.state), (Some("!10 Fix the login & <b>logout</b>"), Some("shop  ·  fix/login"), State::Active));
    let shown: Vec<_> = rows.iter().map(|row| (row.id.as_str(), row.title.as_str(), row.icon.as_ref().unwrap().name.as_deref().unwrap(), row.state.as_slice())).collect();
    assert_eq!(shown, [
        ("open", "Open in GitLab", "open", &[][..]), ("copy-url", "Copy URL", "link", &[]), ("copy-branch", "Copy Branch", "branch", &[]),
        ("review", "Summarize & Review MR", "review", &[State::Active]), ("diagnose", "Diagnose Failed Pipeline", "diagnose", &[State::Active]),
    ]);
    // Back to the same one
    menu.back();
    let (page, rows) = whole(&mut menu);
    assert_eq!((page.id.as_str(), page.select.unwrap(), rows.len()), ("main", format!("{SHOP}10"), 5));
    menu.end();

    let mut menu = start(&fakes, &server, serde_json::json!({"ask": null}));
    assert_eq!(choose(&mut menu, &format!("{SHOP}9")).1.len(), 3);
    menu.act("review", "", "");
    assert_eq!(menu.next(Duration::from_millis(50)), None);
    menu.end();
}

#[test]
fn a_late_answer_does_not_get_in_the_way() {
    let fakes = fakes();
    let server = server(|request| if request.path.contains("assignee") { ASSIGNED.into() } else { std::thread::sleep(Duration::from_millis(400)); REVIEW.into() });
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    menu.until("the first half", |message| matches!(message, ToShell::Set(rows) if rows.len() == 3));
    menu.pick(&format!("{SHOP}9"));
    menu.until("the actions", |message| matches!(message, ToShell::Set(rows) if rows.len() == 5));
    assert_eq!(menu.next(Duration::from_millis(700)), None);
    menu.back();
    assert_eq!(whole(&mut menu).1.len(), 5);
    menu.end();
}

#[test]
fn open_and_copy() {
    let (fakes, server) = (fakes(), answers(ASSIGNED.into(), REVIEW.into()));
    let url = format!("{SHOP}10");
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    choose(&mut menu, &url);
    menu.pick("open");
    close(&mut menu);
    menu.end();
    assert_eq!(fakes.wait("open", 1)[0].args, [url.as_str()]);
    assert!(fakes.calls("notify").is_empty());
    for (i, (action, title, text)) in [("copy-url", "Copied URL", url.as_str()), ("copy-branch", "Copied Branch", "fix/login")].into_iter().enumerate() {
        let mut menu = start(&fakes, &server, serde_json::json!({}));
        choose(&mut menu, &url);
        menu.pick(action);
        close(&mut menu);
        menu.end();
        assert_eq!(fakes.calls("copy")[i].input, text);
        assert_eq!(fakes.wait("notify", i + 1)[i].args, ["-u", "normal", "-n", "nix-mascot-with-clipboard", "--", title, text]);
    }
    fakes.answer("copy", "", Answer { code: 1, ..Default::default() });
    fakes.answer("open", "", Answer { code: 3, ..Default::default() });
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    choose(&mut menu, &url);
    menu.pick("copy-url");
    assert_eq!(error(&mut menu), "Could not copy the URL");
    menu.pick("open");
    close(&mut menu);
    menu.end();
    assert_eq!(fakes.wait("notify", 3)[2].args.last().unwrap(), "Could not open the merge request");
}

#[test]
fn computer_gets_the_prompt() {
    let (fakes, server) = (fakes(), answers(ASSIGNED.into(), REVIEW.into()));
    for (i, (action, prompt, said)) in [
        ("review", "Review !10 in acme/acme-shop: Fix the login & <b>logout</b>\n- sha: bbb222\n- draft: false\n".to_string(), "Reviewing !10 (shop): Fix the login & <b>logout</b>"),
        ("diagnose", format!("Diagnose {SHOP}10 of sam from fix/login to main, 41 acme/acme-shop 10\n"), "Diagnosing CI for !10 (shop): Fix the login & <b>logout</b>"),
    ].into_iter().enumerate() {
        let mut menu = start(&fakes, &server, serde_json::json!({}));
        choose(&mut menu, &format!("{SHOP}10"));
        menu.pick(action);
        assert!(view(&mut menu).busy);
        assert!(rows(&mut menu).iter().all(|row| row.state.contains(&State::Busy) == (row.id == action)));
        close(&mut menu);
        menu.end();
        let call = &fakes.calls("hey-computer")[i];
        // The fake loses the last line break
        assert_eq!((call.args.join(" ").as_str(), call.input.as_str()), ("ask --new --source typed", prompt.trim_end()));
        assert_eq!(fakes.wait("notify", i + 1)[i].args, ["-u", "low", "-n", "nix-mascot-thinking", "-h", "string:synchronous:rofi-gitlab-search", "-t", "3000", "-e", "--", "Hey Computer", said]);
        fakes.wait("waybar", i + 1);
    }
}

#[test]
fn computer_does_not_answer() {
    let (fakes, server) = (fakes(), answers(ASSIGNED.into(), REVIEW.into()));
    fakes.answer("hey-computer", "ask", Answer { code: 1, err: "The daemon is not running\n".into(), wait: 0.2, ..Default::default() });
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    choose(&mut menu, &format!("{SHOP}10"));
    menu.pick("review");
    let begin = Instant::now();
    // One at a time
    menu.pick("copy-url");
    assert_eq!(error(&mut menu), "Could not ask Computer: The daemon is not running");
    assert!(begin.elapsed() > Duration::from_millis(150));
    assert!(fakes.calls("copy").is_empty() && fakes.calls("notify").is_empty() && fakes.calls("waybar").is_empty());
    // A long reason stays in one line of the window
    fakes.answer("hey-computer", "ask", Answer { code: 1, err: "busy ".repeat(30), ..Default::default() });
    menu.pick("review");
    let said = error(&mut menu);
    assert!(said.starts_with("Could not ask Computer: busy busy") && said.ends_with('…') && said.chars().count() == 80, "{said}");
    fakes.answer("hey-computer", "ask", Answer { code: 1, err: "The daemon is not running\n".into(), wait: 0.2, ..Default::default() });
    // The same with the window gone
    menu.pick("review");
    menu.closed(Reason::Cancelled);
    menu.end();
    assert_eq!(fakes.wait("notify", 1)[0].args.last().unwrap(), "Could not ask Computer: The daemon is not running");
    assert!(fakes.calls("waybar").is_empty());
}
