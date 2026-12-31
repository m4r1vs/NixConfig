#![cfg(feature = "obsidian")]
use menus::{
    common::test::{Answer, Fakes, Menu, fakes},
    obsidian::*,
};
use std::{
    ffi::OsStr,
    fs,
    os::unix::{ffi::OsStrExt, fs::symlink},
    path::PathBuf,
    time::{Duration, SystemTime},
};
use wayland_shell_protocol::{Input, Reason, Row, Search, Sort, ToShell};

fn vault(fakes: &Fakes, notes: &[&str]) -> PathBuf {
    let vault = fakes.dir().join("Second Brain");
    fs::create_dir_all(&vault).unwrap();
    let now = SystemTime::now();
    for note in notes {
        let path = vault.join(note);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, "made up").unwrap();
        let _ = fs::File::options()
            .write(true)
            .open(&path)
            .and_then(|f| f.set_modified(now));
    }
    vault
}

fn start(fakes: &Fakes) -> Menu {
    Menu::start(
        run,
        fakes.settings::<Settings>(serde_json::json!({
            "vault": fakes.dir().join("Second Brain"),
            "name": "Jo's Brain/2"
        })),
    )
}

fn rows(menu: &mut Menu) -> Vec<Row> {
    menu.find("the notes", |m| match m {
        ToShell::Set(rows) | ToShell::Rows(rows) => Some(rows),
        _ => None,
    })
}

/// The rows of a search inside of the texts. Those are read in the background, and the rows are sent again
/// once they are there: before this answer can come one without a match, or a second one to the last query
fn rows_by_text(menu: &mut Menu) -> Vec<Row> {
    let by_text = |rows: &[Row]| {
        rows.iter()
            .any(|row| row.section.as_deref() == Some("In the Text"))
    };
    menu.find("notes with this text", |m| match m {
        ToShell::Set(rows) | ToShell::Rows(rows) if by_text(&rows) => Some(rows),
        _ => None,
    })
}

#[test]
fn notes_of_all_folders_and_nothing_else() {
    let fakes = fakes();
    let dir = vault(
        &fakes,
        &[
            "Zoo.md",
            "Inbox.md",
            "Work/Ideas/Shed & Garden.md",
            "Work/plan.md",
            ".obsidian/app.md",
            "Work/.trash/old.md",
            ".hidden.md",
            "picture.png",
            "Work/UPPER.MD",
            "two\nlines.md",
            "Folder.md/inside.md",
        ],
    );
    fs::write(dir.join(OsStr::from_bytes(b"latin\xe9.md")), "").unwrap();
    symlink(dir.join("Zoo.md"), dir.join("Link.md")).unwrap();
    symlink(dir.join("Work"), dir.join("Loop")).unwrap();
    symlink("/nowhere", dir.join("Dead.md")).unwrap();
    let mut menu = start(&fakes);
    let view = menu.find("the page", |m| match m {
        ToShell::View(view) => Some(*view),
        _ => None,
    });
    assert_eq!(
        (
            view.placeholder.as_deref(),
            view.input,
            view.search,
            view.sort,
            view.preview
        ),
        (
            Some("Open Obsidian Note…"),
            Input::Query,
            Search::Title,
            Sort::None,
            true
        )
    );
    let mut ids: Vec<String> = rows(&mut menu).into_iter().map(|r| r.id).collect();
    ids.sort();
    assert_eq!(
        ids,
        [
            "Folder.md/inside",
            "Inbox",
            "Link",
            "Work/Ideas/Shed & Garden",
            "Work/plan",
            "Zoo",
            "two\nlines",
        ]
    );
    menu.until("the end", |m| matches!(m, ToShell::Done(_)));
    menu.end();
    assert!(fakes.calls("open").is_empty() && fakes.calls("notify").is_empty());
}

#[test]
fn a_note_is_opened_when_the_window_is_gone() {
    let fakes = fakes();
    vault(&fakes, &["Work/Über & #1.md"]);
    let mut menu = start(&fakes);
    let id = rows(&mut menu).remove(0).id;
    menu.act(&id, "open", "über");
    menu.until("the menu closes", |m| matches!(m, ToShell::Close(_)));
    assert!(fakes.calls("open").is_empty());
    menu.closed(Reason::Picked);
    menu.end();
    assert_eq!(
        fakes.calls("open")[0].args,
        ["obsidian://open?vault=Jo%27s%20Brain%2F2&file=Work/%C3%9Cber%20%26%20%231"]
    );
    assert_eq!(
        fakes.wait("notify", 1)[0].args,
        [
            "-u",
            "low",
            "-n",
            "nix-mascot-with-notebook",
            "-h",
            "string:synchronous:obsidian",
            "-t",
            "1200",
            "-e",
            "--",
            "Opened in Obsidian:",
            "Work/Über & #1"
        ]
    );
}

#[test]
fn it_only_says_opened_if_it_was() {
    let fakes = fakes();
    vault(&fakes, &["Inbox.md"]);
    fakes.answer(
        "open",
        "",
        Answer {
            code: 3,
            ..Default::default()
        },
    );
    let mut menu = start(&fakes);
    rows(&mut menu);
    menu.pick("Inbox");
    menu.until("the menu closes", |m| matches!(m, ToShell::Close(_)));
    menu.closed(Reason::Picked);
    menu.end();
    let notes = fakes.wait("notify", 1);
    assert_eq!(
        (
            notes.len(),
            notes[0].args.last().unwrap().as_str(),
            notes[0].args[notes[0].args.len() - 2].as_str()
        ),
        (1, "Inbox", "Could not open the note:")
    );
}

#[test]
fn text_without_a_note_does_nothing() {
    let fakes = fakes();
    vault(&fakes, &["Inbox.md"]);
    let mut menu = start(&fakes);
    rows(&mut menu);
    menu.act("", "none", "something new");
    menu.until("the end", |m| matches!(m, ToShell::Done(_)));
    assert_eq!(menu.next(Duration::from_millis(100)), None);
    menu.end();
    assert!(fakes.calls("open").is_empty());
}

#[test]
fn a_vault_that_is_empty_or_missing() {
    let fakes = fakes();
    let mut menu = start(&fakes);
    let path = fakes.dir().join("Second Brain");
    menu.until("the error", |m| {
        matches!(m, ToShell::Error(error) if error.text == format!("Vault not found: {}", path.display()))
    });
    menu.end();
    vault(&fakes, &[]);
    let mut menu = start(&fakes);
    assert!(
        menu.find("the page", |m| match m {
            ToShell::View(view) => view.empty,
            _ => None,
        })
        .starts_with("There are no notes")
    );
    menu.until("the end", |m| matches!(m, ToShell::Done(_)));
    menu.end();
}

#[test]
fn thousands_of_notes() {
    let fakes = fakes();
    let names: Vec<String> = (0..3000)
        .map(|i| format!("{}/A note with a name of a usual length {i}.md", i % 40))
        .collect();
    vault(
        &fakes,
        &names.iter().map(String::as_str).collect::<Vec<_>>(),
    );
    let mut menu = start(&fakes);
    let mut found = 0;
    while found < 3000 {
        found += rows(&mut menu).len();
    }
    menu.end();
}

#[test]
fn recent_groups_search_inside_and_editorial_markdown_preview() {
    let fakes = fakes();
    let dir = vault(&fakes, &["Old.md", "Month.md", "Bread.md", "New.md"]);
    fs::create_dir_all(dir.join("assets")).unwrap();
    fs::write(dir.join("assets/crumb.png"), b"png").unwrap();

    let outside = fakes.dir().join("secret.png");
    fs::write(&outside, b"secret").unwrap();
    symlink(&outside, dir.join("escape.png")).unwrap();

    let day = |ago: u64| SystemTime::now() - Duration::from_secs(ago * 86400 + 60);
    for (note, text, ago) in [
        ("Old", "nothing", 400),
        ("Month", "archived", 15),
        (
            "Bread",
            "---\ntags: [baking]\n---\n# Bread\n> [!TIP]\n> ==sourdough== #loaf [[Starter]]\n- [x] sourdough\n![[crumb.png|200]]\n![escape](escape.png)\n![bad](../secret.png)",
            2,
        ),
        ("New", "with **Sourdough**", 0),
    ] {
        let path = dir.join(format!("{note}.md"));
        fs::write(&path, text).unwrap();
        let when = if ago == 0 {
            SystemTime::now()
        } else {
            day(ago)
        };
        fs::File::options()
            .write(true)
            .open(&path)
            .unwrap()
            .set_modified(when)
            .unwrap();
    }

    let mut menu = start(&fakes);
    let titles = |rows: Vec<Row>| {
        rows.into_iter()
            .map(|row| (row.title, row.section.unwrap_or_default()))
            .collect::<Vec<_>>()
    };
    let pairs = |all: &[(&str, &str)]| {
        all.iter()
            .map(|(a, b)| (a.to_string(), b.to_string()))
            .collect::<Vec<_>>()
    };
    assert_eq!(
        titles(rows(&mut menu)),
        pairs(&[
            ("New", "Last 24 Hours"),
            ("Bread", "Last 7 Days"),
            ("Month", "Last 30 Days"),
            ("Old", "Earlier"),
        ])
    );

    menu.query("sourdough");
    assert_eq!(
        titles(rows_by_text(&mut menu)),
        pairs(&[("New", "In the Text"), ("Bread", "In the Text")])
    );

    menu.select("Bread");
    let preview = menu.find("the preview", |m| match m {
        ToShell::Preview(preview) => Some(*preview),
        _ => None,
    });
    assert!(preview.markdown);
    assert_eq!(preview.id, "Bread");
    assert_eq!(preview.find, ["sourdough"]);
    let body = preview.text.as_deref().unwrap();
    assert!(body.contains("> [!TIP]"), "{body}");
    assert!(body.contains("==sourdough=="), "{body}");
    assert!(body.contains("#loaf"), "{body}");
    assert!(body.contains("[[Starter]]"), "{body}");
    assert!(!body.contains("# Bread"), "{body}");
    assert!(!body.contains("tags:"), "{body}");
    assert!(!body.contains("baking"), "{body}");
    assert_eq!(
        preview
            .facts
            .iter()
            .map(|fact| fact.value.as_str())
            .collect::<Vec<_>>(),
        ["1 of 1 done"]
    );
    assert_eq!(
        preview.images.get("crumb.png"),
        Some(&fs::canonicalize(dir.join("assets/crumb.png")).unwrap())
    );
    assert!(!preview.images.contains_key("escape.png"));
    assert!(!preview.images.contains_key("../secret.png"));
    menu.end();
}

#[test]
fn rapid_select_uses_ram_cache_without_re_reading_disk() {
    let fakes = fakes();
    let dir = vault(&fakes, &["Alpha.md", "Beta.md", "Gamma.md"]);
    fs::write(dir.join("Alpha.md"), "# Alpha\nfirst note").unwrap();
    fs::write(dir.join("Beta.md"), "# Beta\nsecond note").unwrap();
    fs::write(dir.join("Gamma.md"), "# Gamma\nfinal **cached** token").unwrap();

    let mut menu = start(&fakes);
    rows(&mut menu);
    menu.until("done", |m| matches!(m, ToShell::Done(_)));

    // Wait until background `texts` load completes by verifying text search matches Gamma
    menu.query("cached");
    let found = rows_by_text(&mut menu);
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].id, "Gamma");

    // Delete Gamma.md from disk: previewing it now MUST succeed purely from cached RAM text
    fs::remove_file(dir.join("Gamma.md")).unwrap();

    for name in ["Alpha", "Beta", "Alpha", "Beta", "Gamma"] {
        menu.select(name);
    }
    let preview = menu.find("cached gamma preview", |m| match m {
        ToShell::Preview(p) if p.id == "Gamma" => Some(*p),
        _ => None,
    });
    assert!(preview.markdown);
    assert!(
        preview
            .text
            .as_deref()
            .is_some_and(|t| t.contains("final **cached** token")),
        "{:?}",
        preview.text
    );
    menu.end();
}

#[test]
fn today_journal_pinned_first_and_other_journals_hidden_until_searched() {
    let fakes = fakes();
    let today = menus::common::time::today();
    let today_id = format!("Journal/{today}");
    let today_file = format!("{today_id}.md");
    let dir = vault(
        &fakes,
        &[
            "Recent.md",
            "Journal Notes.md",
            today_file.as_str(),
            "Journal/2025-01-01.md",
            "Journal/Archive/2024-12-31.md",
        ],
    );

    let now = SystemTime::now();
    let ago = |secs: u64| now - Duration::from_secs(secs);
    for (rel, body, when) in [
        ("Recent.md", "# Recent\nFresh note", now),
        (
            "Journal/2025-01-01.md",
            "---\njournal: Journal\njournal-date: 2025-01-01\n---\nRemember dentist appointment",
            ago(10),
        ),
        ("Journal/Archive/2024-12-31.md", "Old year archive", ago(60)),
        (
            "Journal Notes.md",
            "Non-journal root note",
            ago(2 * 86_400 + 60),
        ),
        (
            today_file.as_str(),
            &format!("---\njournal: Journal\njournal-date: {today}\n---\n# Gedanken\nHello today"),
            ago(5 * 86_400 + 60),
        ),
    ] {
        let path = dir.join(rel);
        fs::write(&path, body).unwrap();
        fs::File::options()
            .write(true)
            .open(&path)
            .unwrap()
            .set_modified(when)
            .unwrap();
    }

    let mut menu = start(&fakes);
    let default_rows = rows(&mut menu);
    assert_eq!(
        default_rows
            .iter()
            .map(|r| (
                r.id.as_str(),
                r.title.as_str(),
                r.subtitle.as_deref(),
                r.section.as_deref()
            ))
            .collect::<Vec<_>>(),
        vec![
            (
                today_id.as_str(),
                today.as_str(),
                Some("Journal"),
                Some("Today"),
            ),
            ("Recent", "Recent", None, Some("Last 24 Hours")),
            ("Journal Notes", "Journal Notes", None, Some("Last 7 Days"),),
        ]
    );

    // Frontmatter info is omitted from previews (neither facts nor raw YAML)
    menu.select(&today_id);
    let preview = menu.find("today journal preview", |m| match m {
        ToShell::Preview(preview) if preview.id == today_id => Some(*preview),
        _ => None,
    });
    assert!(preview.facts.is_empty(), "{:?}", preview.facts);
    let body = preview.text.as_deref().unwrap();
    assert!(body.contains("Hello today"), "{body}");
    assert!(!body.contains("journal-date"), "{body}");
    assert!(!body.contains("---"), "{body}");

    // Searching by filename finds other journal entries
    menu.query("2025-01-01");
    let by_date = rows(&mut menu);
    assert_eq!(
        by_date.iter().map(|r| r.id.as_str()).collect::<Vec<_>>(),
        ["Journal/2025-01-01"]
    );

    // Searching by body text finds other journal entries too
    menu.query("dentist");
    assert_eq!(
        rows_by_text(&mut menu)
            .iter()
            .map(|r| (r.id.as_str(), r.section.as_deref()))
            .collect::<Vec<_>>(),
        [("Journal/2025-01-01", Some("In the Text"))]
    );

    // Clearing the query returns to the default view with today's journal pinned first
    menu.query("");
    let restored = rows(&mut menu);
    assert_eq!(
        restored.iter().map(|r| r.id.as_str()).collect::<Vec<_>>(),
        [today_id.as_str(), "Recent", "Journal Notes"]
    );

    menu.end();
}
