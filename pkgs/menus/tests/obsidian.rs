#![cfg(feature = "obsidian")]
use menus::{common::test::{Answer, Fakes, Menu, fakes}, obsidian::*};
use std::{ffi::OsStr, fs, os::unix::{ffi::OsStrExt, fs::symlink}, path::PathBuf, time::Duration};
use wayland_shell_protocol::{Reason, Row, Search, Sort, ToShell};

fn vault(fakes: &Fakes, notes: &[&str]) -> PathBuf {
    let vault = fakes.dir().join("Second Brain");
    fs::create_dir_all(&vault).unwrap();
    for note in notes { let path = vault.join(note); fs::create_dir_all(path.parent().unwrap()).unwrap(); fs::write(path, "made up").unwrap() }
    vault
}
fn start(fakes: &Fakes) -> Menu { Menu::start(run, fakes.settings::<Settings>(serde_json::json!({"vault": fakes.dir().join("Second Brain"), "name": "Jo's Brain/2"}))) }
fn rows(menu: &mut Menu) -> Vec<Row> { menu.find("the notes", |m| match m { ToShell::Rows(rows) => Some(rows), _ => None }) }

#[test]
fn notes_of_all_folders_and_nothing_else() {
    let fakes = fakes();
    let dir = vault(&fakes, &["Zoo.md", "Inbox.md", "Work/Ideas/Shed & Garden.md", "Work/plan.md", ".obsidian/app.md", "Work/.trash/old.md", ".hidden.md", "picture.png", "Work/UPPER.MD", "two\nlines.md", "Folder.md/inside.md"]);
    fs::write(dir.join(OsStr::from_bytes(b"latin\xe9.md")), "").unwrap();
    symlink(dir.join("Zoo.md"), dir.join("Link.md")).unwrap();
    symlink(dir.join("Work"), dir.join("Loop")).unwrap();
    symlink("/nowhere", dir.join("Dead.md")).unwrap();
    let mut menu = start(&fakes);
    let view = menu.find("the page", |m| match m { ToShell::View(view) => Some(*view), _ => None });
    assert_eq!((view.placeholder.as_deref(), view.search, view.sort), (Some("Open Obsidian Note…"), Search::Title, Sort::Match));
    assert_eq!(rows(&mut menu).iter().map(|r| r.id.as_str()).collect::<Vec<_>>(), ["Folder.md/inside", "Inbox", "Link", "two\nlines", "Work/Ideas/Shed & Garden", "Work/plan", "Zoo"]);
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
    assert_eq!(fakes.calls("open")[0].args, ["obsidian://open?vault=Jo%27s%20Brain%2F2&file=Work/%C3%9Cber%20%26%20%231"]);
    assert_eq!(fakes.wait("notify", 1)[0].args, ["-u", "low", "-n", "nix-mascot-with-notebook", "-h", "string:synchronous:obsidian", "-t", "1200", "-e", "--", "Opened in Obsidian:", "Work/Über & #1"]);
}

#[test]
fn it_only_says_opened_if_it_was() {
    let fakes = fakes();
    vault(&fakes, &["Inbox.md"]);
    fakes.answer("open", "", Answer { code: 3, ..Default::default() });
    let mut menu = start(&fakes);
    rows(&mut menu);
    menu.pick("Inbox");
    menu.until("the menu closes", |m| matches!(m, ToShell::Close(_)));
    menu.closed(Reason::Picked);
    menu.end();
    let notes = fakes.wait("notify", 1);
    assert_eq!((notes.len(), notes[0].args.last().unwrap().as_str(), notes[0].args[notes[0].args.len() - 2].as_str()), (1, "Inbox", "Could not open the note:"));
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
    menu.until("the error", |m| matches!(m, ToShell::Error(error) if error.text == format!("Vault not found: {}", path.display())));
    menu.end();
    vault(&fakes, &[]);
    let mut menu = start(&fakes);
    assert!(menu.find("the page", |m| match m { ToShell::View(view) => view.empty, _ => None }).starts_with("There are no notes"));
    menu.until("the end", |m| matches!(m, ToShell::Done(_)));
    menu.end();
}

#[test]
fn thousands_of_notes() {
    let fakes = fakes();
    let names: Vec<String> = (0..3000).map(|i| format!("{}/A note with a name of a usual length {i}.md", i % 40)).collect();
    vault(&fakes, &names.iter().map(String::as_str).collect::<Vec<_>>());
    let mut menu = start(&fakes);
    let mut found = 0;
    while found < 3000 { found += rows(&mut menu).len() }
    menu.end();
}
