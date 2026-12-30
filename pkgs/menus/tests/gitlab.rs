#![cfg(feature = "gitlab")]
use menus::{
    common::test::{Answer, Fakes, Menu, Request, Response, Server, fakes, server},
    gitlab::*,
};
use std::{
    fs,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};
use wayland_shell_protocol::{
    FromShell, Input, Progress, Reason, Row, Select, State, ToShell, View,
};

const ASSIGNED: &str = include_str!("fixtures/gitlab/assigned.json");
const REVIEW: &str = include_str!("fixtures/gitlab/review.json");
const SHOP: &str = "https://git.example/acme/acme-shop/-/merge_requests/";

fn answers(assigned: Response, review: Response) -> Server {
    server(move |request| {
        if request.path.contains("assignee_username=") {
            assigned.clone()
        } else if request.path.contains("reviewer_username=") {
            review.clone()
        } else if request.path == "/api/v4/personal_access_tokens/self" {
            r#"{"scopes":["read_api"]}"#.into()
        } else if request.path == "/api/graphql" {
            r#"{"data":{}}"#.into()
        } else {
            Response {
                status: 404,
                ..Default::default()
            }
        }
    })
}
fn failed(status: u16) -> Response {
    Response {
        status,
        ..r#"{"message": "no"}"#.into()
    }
}

fn start(fakes: &Fakes, server: &Server, own: serde_json::Value) -> Menu {
    start_with(fakes, server, own, &[])
}

fn start_with(fakes: &Fakes, server: &Server, own: serde_json::Value, args: &[&str]) -> Menu {
    let token = fakes.dir().join("token");
    if !token.exists() {
        fs::write(&token, "glpat-hidden\r\n").unwrap();
    }
    let mut all = serde_json::json!({
        "url": format!("{}/", server.url),
        "username": "me & you",
        "token_file": token,
        "project_prefix": "acme-",
        "ask": {
            "hey_computer": fakes.program("hey-computer"),
            "review": "Review !{iid} in {project}: {title}\n- sha: {sha}\n- draft: {draft}\n",
            "diagnose": "Diagnose {url} of {author} from {source_branch} to {target_branch}, {project_id} {project_path} {iid}\n"
        },
    });
    all.as_object_mut()
        .unwrap()
        .extend(own.as_object().unwrap().clone());
    Menu::start_with(run, fakes.settings::<Settings>(all), args)
}

fn view(menu: &mut Menu) -> View {
    menu.find("a view", |message| match message {
        ToShell::View(view) => Some(*view),
        _ => None,
    })
}
fn rows(menu: &mut Menu) -> Vec<Row> {
    menu.find("rows", |message| match message {
        ToShell::Set(rows) => Some(rows),
        _ => None,
    })
}
fn error(menu: &mut Menu) -> String {
    menu.find("an error", |message| match message {
        ToShell::Error(error) => Some(error.text),
        _ => None,
    })
}
fn close(menu: &mut Menu) {
    menu.until("the menu closes", |message| {
        matches!(message, ToShell::Close(_))
    });
}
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
    assert!(first.preview);
    assert_eq!(first.placeholder.as_deref(), Some("Search GitLab MRs…"));
    let (page, rows) = whole(&mut menu);
    let shown: Vec<_> = rows
        .iter()
        .map(|row| {
            (
                row.title.as_str(),
                row.subtitle.as_deref().unwrap(),
                row.icon.as_ref().unwrap().name.as_deref().unwrap(),
                row.hint.as_deref(),
                row.state.as_slice(),
            )
        })
        .collect();
    // By the URL as text, and one of which the user is both waits for the review
    assert_eq!(
        shown,
        [
            (
                "!10 Fix the login & <b>logout</b>",
                "shop  ·  fix/login",
                "review",
                None,
                &[State::Active][..]
            ),
            (
                "!9 Show prices in the cart",
                "shop  ·  cart-prices",
                "assigned",
                None,
                &[]
            ),
            (
                "!77 New search index",
                "backend  ·  search-index",
                "review",
                None,
                &[State::Active]
            ),
            (
                "!78 Unfinished",
                "backend  ·  later",
                "review",
                Some("Draft"),
                &[State::Quiet]
            ),
            (
                "!3 Try another font",
                "very-long-proj…  ·  font",
                "assigned",
                Some("Draft"),
                &[State::Quiet]
            ),
        ]
    );
    // Found by all of the name
    assert_eq!(
        rows[4].keywords.as_deref(),
        Some("very-long-project-name font")
    );
    assert_eq!(page.empty, None);
    menu.end();

    let requests = server.requests();
    let mut mr_paths: Vec<_> = requests
        .iter()
        .filter(|request| request.path.starts_with("/api/v4/merge_requests"))
        .map(|request| request.path.as_str())
        .collect();
    mr_paths.sort();
    let path = |who: &str| {
        format!(
            "/api/v4/merge_requests?state=opened&scope=all&per_page=50&{who}_username=me%20%26%20you"
        )
    };
    assert_eq!(mr_paths, [path("assignee"), path("reviewer")]);
    assert!(
        requests
            .iter()
            .all(|request| request.headers["private-token"] == "glpat-hidden")
    );
}

#[test]
fn only_whole_words_are_found() {
    let ids = |rows: &[Row]| {
        rows.iter()
            .map(|row| row.title.split(' ').next().unwrap().to_string())
            .collect::<Vec<_>>()
    };
    // `search` is in it, one letter here and one there, and its URL comes first
    let long = r#"[{"iid": 11, "title": "Some very long title that a person of our branch had written", "web_url": "https://git.example/a", "source_branch": "long"}]"#;
    let (fakes, server) = (fakes(), answers(long.into(), REVIEW.into()));
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    let first = view(&mut menu);
    assert_eq!((first.input, first.query), (Input::Query, None));
    let (page, all) = whole(&mut menu);
    assert_eq!(
        (ids(&all), page.empty),
        (
            vec!["!11".to_string(), "!10".into(), "!77".into(), "!78".into()],
            None
        )
    );
    for (text, expected) in [
        ("Search", vec!["!77"]),
        ("index new", vec!["!77"]),
        ("!78", vec!["!78"]),
        ("backend", vec!["!77", "!78"]),
        ("fix/login", vec!["!10"]),
        ("srch", vec![]),
        ("search zebra", vec![]),
        ("", vec!["!11", "!10", "!77", "!78"]),
    ] {
        menu.query(text);
        assert_eq!(ids(&rows(&mut menu)), expected, "{text}");
    }
    // Enter without a match, and Enter before the rows for the last key
    menu.act("https://git.example/a", "", "srch");
    menu.act("https://git.example/a", "", "search");
    let page = view(&mut menu);
    assert_eq!(
        (page.body.unwrap().text.as_deref(), page.query.as_deref()),
        (Some("!77 New search index"), Some(""))
    );
    rows(&mut menu);
    // The text is there again, and it is that of the rows
    menu.back();
    let page = view(&mut menu);
    assert_eq!(
        (page.id.as_str(), page.query.as_deref()),
        ("main", Some("search"))
    );
    assert_eq!(ids(&rows(&mut menu)), ["!77"]);
    // Only once, or it would replace what is typed next
    assert_eq!(view(&mut menu).query, None);
    menu.end();
}

#[test]
fn a_search_before_all_are_there() {
    let fakes = fakes();
    let server = server(|request| {
        if request.path.contains("assignee") {
            ASSIGNED.into()
        } else if request.path.contains("reviewer") {
            std::thread::sleep(Duration::from_millis(300));
            REVIEW.into()
        } else {
            r#"{"data":{}}"#.into()
        }
    });
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    menu.query("index");
    let (page, rows) = whole(&mut menu);
    assert_eq!(
        (page.query, rows.len(), rows[0].title.as_str()),
        (None, 1, "!77 New search index")
    );
    menu.end();
}

#[test]
fn all_pages_are_read() {
    let one = |iid: u32| {
        format!(r#"[{{"iid": {iid}, "title": "T", "web_url": "https://git.example/{iid}"}}]"#)
    };
    let page = |request: &Request| {
        request
            .path
            .split_once("&page=")
            .map_or(1, |(_, page)| page.parse().unwrap())
    };
    let next = move |request: &Request, last: u32| Response {
        headers: vec![(
            "X-Next-Page".into(),
            if page(request) < last {
                (page(request) + 1).to_string()
            } else {
                String::new()
            },
        )],
        ..one(page(request)).as_str().into()
    };
    let (fakes, server) = (
        fakes(),
        server(move |request| {
            if request.path.contains("assignee") {
                next(request, 3)
            } else if request.path.contains("reviewer") {
                "[]".into()
            } else {
                r#"{"data":{}}"#.into()
            }
        }),
    );
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    assert_eq!(
        whole(&mut menu)
            .1
            .iter()
            .map(|row| row.title.as_str())
            .collect::<Vec<_>>(),
        ["!1 T", "!2 T", "!3 T"]
    );
    menu.end();

    // One that always names the same page, and one that fails on the second
    for (status, expected) in [
        (200, None),
        (
            500,
            Some("Some merge requests are missing: GitLab is not reachable"),
        ),
    ] {
        let server = crate::server(move |request| {
            if request.path.contains("reviewer") {
                return "[]".into();
            }
            if !request.path.contains("assignee") {
                return r#"{"data":{}}"#.into();
            }
            Response {
                status: if page(request) == 2 { status } else { 200 },
                headers: vec![("X-Next-Page".into(), "2".into())],
                ..one(1).as_str().into()
            }
        });
        let mut menu = start(&fakes, &server, serde_json::json!({}));
        assert_eq!(whole(&mut menu).1.len(), 1);
        if let Some(expected) = expected {
            assert_eq!(error(&mut menu), expected);
        }
        menu.end();
        let mr_requests = server
            .requests()
            .into_iter()
            .filter(|r| r.path.starts_with("/api/v4/merge_requests"))
            .count();
        assert_eq!(mr_requests, 3);
    }
}

#[test]
fn nothing_and_failures() {
    let fakes = fakes();
    let mut menu = start(
        &fakes,
        &answers("[]".into(), "[]".into()),
        serde_json::json!({}),
    );
    let (page, rows) = whole(&mut menu);
    assert_eq!(
        (page.empty.as_deref(), rows.len()),
        (Some("Nothing assigned to you and no review requested"), 0)
    );
    assert_eq!(menu.next(Duration::from_millis(50)), None);
    menu.end();
    for (assigned, review, expected) in [
        (failed(500), failed(500), "GitLab is not reachable"),
        (failed(500), "[]".into(), "GitLab is not reachable"),
        ("<html>".into(), "[]".into(), "GitLab is not reachable"),
        (failed(401), failed(500), "GitLab does not accept the token"),
        (failed(403), failed(403), "GitLab does not accept the token"),
        (
            ASSIGNED.into(),
            failed(500),
            "Some merge requests are missing: GitLab is not reachable",
        ),
        (
            failed(401),
            REVIEW.into(),
            "Some merge requests are missing: GitLab does not accept the token",
        ),
    ] {
        let mut menu = start(&fakes, &answers(assigned, review), serde_json::json!({}));
        assert_eq!(error(&mut menu), expected);
        // Not that there is nothing
        assert!(!menu.log().last().unwrap().contains("Nothing assigned"));
        menu.end();
    }
    let mut menu = start(
        &fakes,
        &answers("[]".into(), "[]".into()),
        serde_json::json!({"url": "http://127.0.0.1:1"}),
    );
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
    let mut menu = start(
        &fakes,
        &answers(ASSIGNED.into(), failed(401)),
        serde_json::json!({}),
    );
    choose(&mut menu, &format!("{SHOP}9"));
    menu.pick("review");
    close(&mut menu);
    assert!(!menu.log().concat().contains("hidden"));
    menu.end();
    assert!(
        !format!(
            "{:?} {:?}",
            fakes.calls("hey-computer"),
            fakes.wait("notify", 1)
        )
        .contains("hidden")
    );
}

#[test]
fn the_actions_of_one() {
    let (fakes, server) = (fakes(), answers(ASSIGNED.into(), REVIEW.into()));
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    let (page, rows) = choose(&mut menu, &format!("{SHOP}10"));
    assert_eq!(
        (
            page.placeholder.as_deref(),
            page.parent.as_deref(),
            page.busy,
            page.preview
        ),
        (Some("Select an Action…"), Some("main"), false, true)
    );
    assert_eq!(
        (page.select.as_deref(), page.query.as_deref()),
        (Some("open"), Some(""))
    );
    // Body stays present so narrow monitors (without preview pane) clearly identify the MR
    let body = page.body.unwrap();
    assert_eq!(
        (body.text.as_deref(), body.detail.as_deref(), body.state),
        (
            Some("!10 Fix the login & <b>logout</b>"),
            Some("shop  ·  fix/login"),
            State::Active
        )
    );
    let shown: Vec<_> = rows
        .iter()
        .map(|row| {
            (
                row.id.as_str(),
                row.title.as_str(),
                row.icon.as_ref().unwrap().name.as_deref().unwrap(),
                row.state.as_slice(),
            )
        })
        .collect();
    assert_eq!(
        shown,
        [
            ("open", "Open in GitLab", "open", &[][..]),
            ("copy-url", "Copy URL", "link", &[]),
            ("copy-branch", "Copy Branch", "branch", &[]),
            (
                "review",
                "Summarize & Review MR",
                "review",
                &[State::Active]
            ),
            (
                "diagnose",
                "Diagnose Failed Pipeline",
                "diagnose",
                &[State::Active]
            ),
        ]
    );
    // Back to the same one
    menu.back();
    let (page, rows) = whole(&mut menu);
    assert_eq!(
        (page.id.as_str(), page.select.unwrap(), rows.len()),
        ("main", format!("{SHOP}10"), 5)
    );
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
    let server = server(|request| {
        if request.path.contains("assignee") {
            ASSIGNED.into()
        } else if request.path.contains("reviewer") {
            std::thread::sleep(Duration::from_millis(400));
            REVIEW.into()
        } else if request.path == "/api/v4/personal_access_tokens/self" {
            r#"{"scopes":["read_api"]}"#.into()
        } else {
            r#"{"data":{}}"#.into()
        }
    });
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    menu.until(
        "the first half",
        |message| matches!(message, ToShell::Set(rows) if rows.len() == 3),
    );
    menu.pick(&format!("{SHOP}9"));
    menu.until(
        "the actions",
        |message| matches!(message, ToShell::Set(rows) if rows.len() == 5),
    );
    // Wait past the delayed review response; we stay on the actions page without returning to main
    let deadline = Instant::now() + Duration::from_millis(700);
    while let Some(msg) = menu.next(deadline.saturating_duration_since(Instant::now())) {
        if let ToShell::View(v) = msg {
            assert_ne!(v.id, "main");
        }
    }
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
    for (i, (action, title, text)) in [
        ("copy-url", "Copied URL", url.as_str()),
        ("copy-branch", "Copied Branch", "fix/login"),
    ]
    .into_iter()
    .enumerate()
    {
        let mut menu = start(&fakes, &server, serde_json::json!({}));
        choose(&mut menu, &url);
        menu.pick(action);
        close(&mut menu);
        menu.end();
        assert_eq!(fakes.calls("copy")[i].input, text);
        assert_eq!(
            fakes.wait("notify", i + 1)[i].args,
            [
                "-u",
                "normal",
                "-n",
                "nix-mascot-with-clipboard",
                "--",
                title,
                text
            ]
        );
    }
    fakes.answer(
        "copy",
        "",
        Answer {
            code: 1,
            ..Default::default()
        },
    );
    fakes.answer(
        "open",
        "",
        Answer {
            code: 3,
            ..Default::default()
        },
    );
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    choose(&mut menu, &url);
    menu.pick("copy-url");
    assert_eq!(error(&mut menu), "Could not copy the URL");
    menu.pick("open");
    close(&mut menu);
    menu.end();
    assert_eq!(
        fakes.wait("notify", 3)[2].args.last().unwrap(),
        "Could not open the merge request"
    );
}

#[test]
fn computer_gets_the_prompt() {
    let (fakes, server) = (fakes(), answers(ASSIGNED.into(), REVIEW.into()));
    for (i, (action, prompt, said)) in [
        (
            "review",
            "Review !10 in acme/acme-shop: Fix the login & <b>logout</b>\n- sha: bbb222\n- draft: false\n"
                .to_string(),
            "Reviewing !10 (shop): Fix the login & <b>logout</b>",
        ),
        (
            "diagnose",
            format!(
                "Diagnose {SHOP}10 of sam from fix/login to main, 41 acme/acme-shop 10\n"
            ),
            "Diagnosing CI for !10 (shop): Fix the login & <b>logout</b>",
        ),
    ]
    .into_iter()
    .enumerate()
    {
        let mut menu = start(&fakes, &server, serde_json::json!({}));
        choose(&mut menu, &format!("{SHOP}10"));
        menu.pick(action);
        assert!(view(&mut menu).busy);
        assert!(
            rows(&mut menu)
                .iter()
                .all(|row| row.state.contains(&State::Busy) == (row.id == action))
        );
        close(&mut menu);
        menu.end();
        let call = &fakes.calls("hey-computer")[i];
        // The fake loses the last line break
        assert_eq!(
            (call.args.join(" ").as_str(), call.input.as_str()),
            ("ask --new --source typed", prompt.trim_end())
        );
        assert_eq!(
            fakes.wait("notify", i + 1)[i].args,
            [
                "-u",
                "low",
                "-n",
                "nix-mascot-thinking",
                "-h",
                "string:synchronous:rofi-gitlab-search",
                "-t",
                "3000",
                "-e",
                "--",
                "Hey Computer",
                said
            ]
        );
        fakes.wait("waybar", i + 1);
    }
}

#[test]
fn computer_does_not_answer() {
    let (fakes, server) = (fakes(), answers(ASSIGNED.into(), REVIEW.into()));
    fakes.answer(
        "hey-computer",
        "ask",
        Answer {
            code: 1,
            err: "The daemon is not running\n".into(),
            wait: 0.2,
            ..Default::default()
        },
    );
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    choose(&mut menu, &format!("{SHOP}10"));
    menu.pick("review");
    let begin = Instant::now();
    // One at a time
    menu.pick("copy-url");
    assert_eq!(
        error(&mut menu),
        "Could not ask Computer: The daemon is not running"
    );
    assert!(begin.elapsed() > Duration::from_millis(150));
    assert!(
        fakes.calls("copy").is_empty()
            && fakes.calls("notify").is_empty()
            && fakes.calls("waybar").is_empty()
    );
    fakes.answer(
        "hey-computer",
        "ask",
        Answer {
            code: 1,
            err: "The daemon is not running\n".into(),
            wait: 0.2,
            ..Default::default()
        },
    );
    // The same with the window gone
    menu.pick("review");
    menu.closed(Reason::Cancelled);
    menu.end();
    assert_eq!(
        fakes.wait("notify", 1)[0].args.last().unwrap(),
        "Could not ask Computer: The daemon is not running"
    );
    assert!(fakes.calls("waybar").is_empty());
}

fn pipeline_server(scopes_json: &'static str, retried: Arc<AtomicBool>) -> Server {
    server(move |request| {
        let path = request.path.as_str();
        if path.contains("assignee_username=") {
            return ASSIGNED.into();
        }
        if path.contains("/merge_requests?") {
            return REVIEW.into();
        }
        if path == "/api/v4/personal_access_tokens/self" {
            return scopes_json.into();
        }
        if path.ends_with("/trace") {
            return "$ make\n\u{1b}[31mERROR: no\u{1b}[0m\n".into();
        }
        if path.ends_with("/retry") {
            retried.store(true, Ordering::SeqCst);
            return "{}".into();
        }
        let status = if retried.load(Ordering::SeqCst) {
            "RUNNING"
        } else {
            "FAILED"
        };
        let jobs = if request.body.contains(" jobs(") {
            format!(
                r#", "jobs": {{"nodes": [{{"id": "gid://gitlab/Ci::Build/7", "name": "unit", "status": "{status}", "startedAt": "2026-01-01T00:00:00Z", "duration": 64, "stage": {{"name": "test"}}}}]}}"#
            )
        } else {
            String::new()
        };
        let one = |status: &str, jobs: &str| {
            format!(
                r#"{{"mergeRequest": {{"headPipeline": {{"id": "gid://gitlab/Ci::Pipeline/5", "status": "{status}", "stages": {{"nodes": [{{"name": "test", "status": "{status}", "detailedStatus": {{"group": "x"}}}}]}}{jobs}}}}}}}"#
            )
        };
        format!(
            r#"{{"data": {{"m0": {}, "m1": {{"mergeRequest": {{"headPipeline": null}}}}}}}}"#,
            one(status, &jobs)
        )
        .as_str()
        .into()
    })
}

/// Live stages in the list, jobs + failed job log tail beside the list, and immediate Retry when
/// the token has `scopes: ["api"]`.
#[test]
fn pipelines_and_retry_with_api_scope() {
    let fakes = fakes();
    let retried = Arc::new(AtomicBool::new(false));
    let server = pipeline_server(r#"{"scopes":["api"]}"#, retried.clone());
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    let (page, rows) = whole(&mut menu);
    assert!(page.preview);
    let first = rows[0].id.clone();

    let steps = menu.find("the steps", |m| match m {
        ToShell::Update(update) => Some((
            update.id,
            update
                .steps
                .unwrap_or_default()
                .iter()
                .map(|step| step.state)
                .collect::<Vec<_>>(),
        )),
        _ => None,
    });
    assert_eq!(steps, (first.clone(), vec![Progress::Failed]));

    menu.send(FromShell::Select(Select {
        view: "main".into(),
        id: first.clone(),
    }));
    let preview = |menu: &mut Menu, state: Progress| {
        menu.find("the jobs", |m| match m {
            ToShell::Preview(p)
                if p.entries
                    .iter()
                    .any(|e| e.title == "unit" && e.state == state) =>
            {
                Some(*p)
            }
            _ => None,
        })
    };
    let shown = preview(&mut menu, Progress::Failed);
    assert_eq!(
        (
            shown.id.as_str(),
            shown.text.as_deref(),
            shown.mono,
            shown.entries[0].hint.as_deref()
        ),
        (
            first.as_str(),
            Some("$ make\nERROR: no"),
            true,
            Some("1:04")
        )
    );

    // Open MR actions page: keeps `body` for narrow screens AND shows Retry (without confirm)
    menu.pick(&first);
    let actions_view = view(&mut menu);
    assert!(actions_view.preview);
    assert!(actions_view.body.is_some());

    let actions = menu.find("actions with retry", |m| match m {
        ToShell::Set(rows) if rows.iter().any(|r| r.id == "retry") => Some(rows),
        _ => None,
    });
    let retry_row = actions.iter().find(|r| r.id == "retry").unwrap();
    assert!(retry_row.actions.iter().all(|a| a.confirm.is_none()));

    // Picking retry runs immediately without a confirmation prompt
    menu.pick("retry");
    let shown = preview(&mut menu, Progress::Running);
    assert!(shown.text.is_none() && shown.entries[0].since.is_some());
    assert!(!menu.log().concat().contains("glpat"));
    menu.end();

    let reqs = server.requests();
    assert!(
        reqs.iter()
            .any(|r| r.method == "POST" && r.path.ends_with("/pipelines/5/retry"))
    );
    // Token scope check runs ONCE per session
    assert_eq!(
        reqs.iter()
            .filter(|r| r.path == "/api/v4/personal_access_tokens/self")
            .count(),
        1
    );
    // Trace request asks for tail range
    let trace_req = reqs.iter().find(|r| r.path.ends_with("/trace")).unwrap();
    assert_eq!(
        trace_req.headers.get("range").map(String::as_str),
        Some("bytes=-65536")
    );
}

/// Without `"api"` scope (e.g. `scopes: ["read_api"]`), Retry Failed Jobs is hidden and blocked.
#[test]
fn retry_hidden_without_api_scope() {
    let fakes = fakes();
    let retried = Arc::new(AtomicBool::new(false));
    let server = pipeline_server(r#"{"scopes":["read_api"]}"#, retried.clone());
    let mut menu = start(&fakes, &server, serde_json::json!({}));
    let (_page, rows) = whole(&mut menu);
    let first = rows[0].id.clone();

    // Wait for failed pipeline stages
    menu.until(
        "failed steps",
        |m| matches!(m, ToShell::Update(u) if u.id == first),
    );

    // Open MR actions page
    menu.pick(&first);
    let actions_view = view(&mut menu);
    assert!(actions_view.body.is_some());
    let mut actions = self::rows(&mut menu);
    // Wait briefly for the scope check (already in flight) to settle if it hasn't yet
    let deadline = Instant::now() + Duration::from_millis(500);
    while let Some(msg) = menu.next(deadline.saturating_duration_since(Instant::now())) {
        if let ToShell::Set(r) = msg {
            actions = r;
        }
    }
    assert!(
        actions.iter().all(|r| r.id != "retry"),
        "retry should be hidden for read_api token: {actions:?}"
    );

    // Even picking "retry" directly does not call GitLab retry endpoint
    menu.pick("retry");
    assert_eq!(menu.next(Duration::from_millis(150)), None);
    menu.end();

    let reqs = server.requests();
    assert!(
        reqs.iter()
            .filter(|r| r.path == "/api/v4/personal_access_tokens/self")
            .count()
            == 1
    );
    assert!(!retried.load(Ordering::SeqCst));
    assert!(reqs.iter().all(|r| !r.path.ends_with("/retry")));
}

/// A huge trace response when a server ignores `Range` is bounded and never blocks/OOMs the preview.
#[test]
fn huge_trace_is_bounded_and_uses_range() {
    let fakes = fakes();
    let server = server(|request| {
        let path = request.path.as_str();
        if path.contains("assignee_username=") {
            return ASSIGNED.into();
        }
        if path.contains("/merge_requests?") {
            return REVIEW.into();
        }
        if path == "/api/v4/personal_access_tokens/self" {
            return r#"{"scopes":["read_api"]}"#.into();
        }
        if path.ends_with("/trace") {
            // Deliberately ignore Range and send >262_144 bytes
            return Response {
                status: 200,
                body: "A".repeat(400_000),
                ..Default::default()
            };
        }
        let mut head = serde_json::json!({
            "id": "gid://gitlab/Ci::Pipeline/9",
            "status": "FAILED",
            "stages": {
                "nodes": [{
                    "name": "test",
                    "status": "FAILED",
                    "detailedStatus": { "group": "failed" }
                }]
            }
        });
        if request.body.contains(" jobs(") {
            head["jobs"] = serde_json::json!({
                "nodes": [{
                    "id": "gid://gitlab/Ci::Build/99",
                    "name": "huge",
                    "status": "FAILED",
                    "duration": 12,
                    "stage": { "name": "test" }
                }]
            });
        }
        serde_json::json!({ "data": { "m0": { "mergeRequest": { "headPipeline": head } } } })
            .to_string()
            .as_str()
            .into()
    });

    let mut menu = start(&fakes, &server, serde_json::json!({}));
    let (_page, rows) = whole(&mut menu);
    let first = rows[0].id.clone();
    menu.select(&first);
    let shown = menu.find("preview with huge job", |m| match m {
        ToShell::Preview(p) if p.entries.iter().any(|e| e.title == "huge") => Some(*p),
        _ => None,
    });
    // Bounded out: jobs are shown cleanly and `text` is None
    assert_eq!(shown.text, None);
    menu.end();

    let trace = server
        .requests()
        .into_iter()
        .find(|r| r.path.ends_with("/trace"))
        .expect("trace request");
    assert_eq!(
        trace.headers.get("range").map(String::as_str),
        Some("bytes=-65536")
    );
}

#[test]
fn curated_only_deck_preserves_order_fetches_teammate_mrs_with_live_ci_and_actions() {
    let fakes = fakes();
    let retried = Arc::new(AtomicBool::new(false));
    let retried_srv = retried.clone();
    let server = server(move |request| {
        let path = request.path.as_str();
        if path == "/api/v4/personal_access_tokens/self" {
            return r#"{"scopes":["api"]}"#.into();
        }
        if path == "/api/v4/projects/99/jobs/701/trace" {
            return "$ cargo test\n\u{1b}[31mERROR: teammate fail\u{1b}[0m\n".into();
        }
        if path == "/api/v4/projects/99/pipelines/55/retry" {
            retried_srv.store(true, Ordering::SeqCst);
            return "{}".into();
        }
        if path == "/api/graphql" {
            let body: serde_json::Value = serde_json::from_str(&request.body).unwrap();
            let q = body["query"].as_str().unwrap();
            if q.contains("diffHeadSha") {
                return serde_json::json!({
                    "data": {
                        "m0": {
                            "id": "gid://gitlab/Project/99",
                            "fullPath": "team/acme-payments",
                            "mergeRequest": {
                                "iid": "412",
                                "title": "Fix Stripe webhook retries",
                                "webUrl": "https://git.example/team/acme-payments/-/merge_requests/412",
                                "sourceBranch": "fix/webhooks",
                                "targetBranch": "main",
                                "diffHeadSha": "abc999",
                                "draft": false,
                                "author": { "username": "teammate" },
                                "reviewers": { "nodes": [] }
                            }
                        },
                        "m1": {
                            "id": "gid://gitlab/Project/41",
                            "fullPath": "acme/acme-shop",
                            "mergeRequest": {
                                "iid": "10",
                                "title": "Earlier alphabetically by URL",
                                "webUrl": "https://git.example/acme/acme-shop/-/merge_requests/10",
                                "sourceBranch": "feat/shop",
                                "targetBranch": "main",
                                "diffHeadSha": "def111",
                                "draft": false,
                                "author": { "username": "sam" },
                                "reviewers": { "nodes": [{ "username": "me & you" }] }
                            }
                        }
                    }
                })
                .to_string()
                .as_str()
                .into();
            }
            let status = if retried_srv.load(Ordering::SeqCst) {
                "RUNNING"
            } else {
                "FAILED"
            };
            let mut m0_pipe = serde_json::json!({
                "id": "gid://gitlab/Ci::Pipeline/55",
                "status": status,
                "stages": {
                    "nodes": [{
                        "name": "test",
                        "status": status,
                        "detailedStatus": { "group": "failed" }
                    }]
                }
            });
            if q.contains(" jobs(") {
                m0_pipe["jobs"] = serde_json::json!({
                    "nodes": [{
                        "id": "gid://gitlab/Ci::Build/701",
                        "name": "webhook-tests",
                        "status": status,
                        "startedAt": "2026-01-01T00:00:00Z",
                        "duration": 42,
                        "stage": { "name": "test" }
                    }]
                });
            }
            return serde_json::json!({
                "data": {
                    "m0": { "mergeRequest": { "headPipeline": m0_pipe } },
                    "m1": {
                        "mergeRequest": {
                            "headPipeline": {
                                "id": "gid://gitlab/Ci::Pipeline/56",
                                "status": "SUCCESS",
                                "stages": {
                                    "nodes": [{
                                        "name": "build",
                                        "status": "SUCCESS",
                                        "detailedStatus": { "group": "success" }
                                    }]
                                }
                            }
                        }
                    }
                }
            })
            .to_string()
            .as_str()
            .into();
        }
        Response {
            status: 404,
            ..Default::default()
        }
    });

    // Pass teammate MR first (even though its URL sorts AFTER `acme/acme-shop!10`)
    let mut menu = start_with(
        &fakes,
        &server,
        serde_json::json!({}),
        &[
            "--only",
            "https://git.example/team/acme-payments/-/merge_requests/412/diffs#note_9,acme/acme-shop!10",
            "--select",
            "team/acme-payments!412",
        ],
    );
    let (page, rows) = whole(&mut menu);
    assert_eq!(
        page.placeholder.as_deref(),
        Some("Previewing 2 Merge Requests…")
    );
    assert_eq!(page.sort, wayland_shell_protocol::Sort::None);
    assert_eq!(page.status, None);
    assert_eq!(
        rows.iter().map(|r| r.title.as_str()).collect::<Vec<_>>(),
        [
            "!412 Fix Stripe webhook retries",
            "!10 Earlier alphabetically by URL",
        ]
    );
    assert_eq!(
        page.select.as_deref(),
        Some("https://git.example/team/acme-payments/-/merge_requests/412")
    );

    // Live pipeline steps + jobs + failing tail log arrive for the teammate MR automatically via `--select`
    let preview = menu.find("teammate failing job preview", |m| match m {
        ToShell::Preview(p)
            if p.entries.iter().any(|e| e.title == "webhook-tests")
                && p.text.as_deref() == Some("$ cargo test\nERROR: teammate fail") =>
        {
            Some(*p)
        }
        _ => None,
    });
    assert!(
        preview.facts.iter().any(|f| f.value == "teammate"),
        "expected teammate author fact: {:?}",
        preview.facts
    );

    // Filtering inside the curated deck still works and preserves order
    menu.query("webhook");
    let filtered = self::rows(&mut menu);
    assert_eq!(filtered.len(), 1);
    assert_eq!(filtered[0].title, "!412 Fix Stripe webhook retries");
    menu.query("");
    assert_eq!(self::rows(&mut menu).len(), 2);

    // Actions (Retry Failed Jobs, Copy Branch, Review MR, Open in GitLab) all work on teammate MR
    menu.pick("https://git.example/team/acme-payments/-/merge_requests/412");
    let actions = menu.find("actions with retry", |m| match m {
        ToShell::Set(rows) if rows.iter().any(|r| r.id == "retry") => Some(rows),
        _ => None,
    });
    assert!(actions.iter().any(|r| r.id == "open"));
    assert!(actions.iter().any(|r| r.id == "copy-branch"));
    assert!(actions.iter().any(|r| r.id == "review"));
    menu.pick("retry");
    menu.find("retried preview", |m| match m {
        ToShell::Preview(p)
            if p.entries
                .iter()
                .any(|e| e.title == "webhook-tests" && e.state == Progress::Running) =>
        {
            Some(*p)
        }
        _ => None,
    });
    menu.end();

    let reqs = server.requests();
    assert!(retried.load(Ordering::SeqCst));
    // Pure full-path `--only` deck skips REST assigned/review list fetches completely
    assert!(
        reqs.iter()
            .all(|r| !r.path.starts_with("/api/v4/merge_requests?")),
        "unexpected REST list fetch: {reqs:?}"
    );
}

#[test]
fn curated_only_resolves_short_refs_default_project_dedups_and_handles_missing() {
    let fakes = fakes();
    let server = server(|request| {
        let path = request.path.as_str();
        if path.contains("assignee_username=") {
            return ASSIGNED.into();
        }
        if path.contains("reviewer_username=") {
            return REVIEW.into();
        }
        if path == "/api/v4/personal_access_tokens/self" {
            return r#"{"scopes":["read_api"]}"#.into();
        }
        if path == "/api/graphql" {
            let body: serde_json::Value = serde_json::from_str(&request.body).unwrap();
            let q = body["query"].as_str().unwrap();
            if q.contains("diffHeadSha") {
                return serde_json::json!({
                    "data": {
                        "m0": {
                            "id": "gid://gitlab/Project/41",
                            "fullPath": "acme/acme-shop",
                            "mergeRequest": {
                                "iid": "500",
                                "title": "Default project MR",
                                "webUrl": "https://git.example/acme/acme-shop/-/merge_requests/500",
                                "sourceBranch": "feat/default",
                                "targetBranch": "main",
                                "diffHeadSha": "500sha",
                                "draft": false,
                                "author": { "username": "alex" },
                                "reviewers": { "nodes": [] }
                            }
                        },
                        "m1": {
                            "id": "gid://gitlab/Project/41",
                            "fullPath": "acme/acme-shop",
                            "mergeRequest": null
                        }
                    }
                })
                .to_string()
                .as_str()
                .into();
            }
            return r#"{"data":{}}"#.into();
        }
        Response {
            status: 404,
            ..Default::default()
        }
    });

    // Mix of short project!iid (from assigned/review), bare iid (resolved via default_project),
    // duplicate !78, and a missing ref !999
    let mut menu = start_with(
        &fakes,
        &server,
        serde_json::json!({ "default_project": "acme/acme-shop" }),
        &["--only", "backend!78,500", "--only=shop!9,!78,999"],
    );
    let (page, rows) = whole(&mut menu);
    assert_eq!(
        page.placeholder.as_deref(),
        Some("Previewing 3 Merge Requests…")
    );
    assert_eq!(page.status.as_deref(), Some("1 not found"));
    assert_eq!(
        rows.iter().map(|r| r.title.as_str()).collect::<Vec<_>>(),
        [
            "!78 Unfinished",
            "!500 Default project MR",
            "!9 Show prices in the cart",
        ]
    );
    menu.end();

    // When NONE of the requested refs exist, show a clear curated empty message
    let mut empty_menu = start_with(
        &fakes,
        &server,
        serde_json::json!({}),
        &["--only", "not-a-valid-ref"],
    );
    let (page, rows) = whole(&mut empty_menu);
    assert!(rows.is_empty());
    assert_eq!(
        page.empty.as_deref(),
        Some("None of the requested merge requests were found")
    );
    empty_menu.end();
}

#[test]
fn filter_and_select_flags_prepopulate_query_and_select_row() {
    let (fakes, server) = (fakes(), answers(ASSIGNED.into(), REVIEW.into()));
    let mut menu = start_with(
        &fakes,
        &server,
        serde_json::json!({}),
        &["--filter", "backend", "--select", "!78"],
    );
    let first = view(&mut menu);
    assert_eq!(first.query.as_deref(), Some("backend"));
    let (page, rows) = whole(&mut menu);
    assert_eq!(page.query, None);
    assert_eq!(
        rows.iter().map(|r| r.title.as_str()).collect::<Vec<_>>(),
        ["!77 New search index", "!78 Unfinished"]
    );
    assert_eq!(
        page.select.as_deref(),
        Some("https://git.example/acme/backend/-/merge_requests/78")
    );
    let preview = menu.find("pre-selected preview", |m| match m {
        ToShell::Preview(p) if p.id == "https://git.example/acme/backend/-/merge_requests/78" => {
            Some(*p)
        }
        _ => None,
    });
    assert_eq!(preview.title.as_deref(), Some("!78 Unfinished"));
    menu.end();
}
