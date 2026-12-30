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
    let set = |menu: &mut Menu| {
        menu.find("the notes", |m| match m {
            ToShell::Set(rows) => Some(rows),
            _ => None,
        })
        .into_iter()
        .map(|row| (row.title, row.section.unwrap_or_default()))
        .collect::<Vec<_>>()
    };
    let pairs = |all: &[(&str, &str)]| {
        all.iter()
            .map(|(a, b)| (a.to_string(), b.to_string()))
            .collect::<Vec<_>>()
    };
    assert_eq!(
        set(&mut menu),
        pairs(&[
            ("New", "Last 24 Hours"),
            ("Bread", "Last 7 Days"),
            ("Month", "Last 30 Days"),
            ("Old", "Earlier"),
        ])
    );

    menu.query("sourdough");
    let mut found = set(&mut menu);
    if found.is_empty() {
        found = set(&mut menu);
    }
    assert_eq!(
        found,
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
    assert_eq!(
        preview
            .facts
            .iter()
            .map(|fact| fact.value.as_str())
            .collect::<Vec<_>>(),
        ["#baking", "1 of 1 done"]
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
    let mut found = rows(&mut menu);
    if found.is_empty() {
        found = rows(&mut menu);
    }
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
