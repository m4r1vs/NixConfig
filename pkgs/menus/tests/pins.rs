#![cfg(feature = "pins")]
use menus::{common::test::{Answer, Fakes, Menu, fakes}, pins::*};
use std::{fs, time::{Duration, Instant}};
use wayland_shell_protocol::{Reason, Row, State, ToShell, View};

const NONE: &str = r#"{"ok": true, "browsers": [], "count": 0, "tabs": []}"#;

/// The tabs of tests/fixtures/pins, with an icon that is there
fn tabs(fakes: &Fakes) -> String {
    let icon = fakes.dir().join("icon.png");
    fs::write(&icon, "").unwrap();
    include_str!("fixtures/pins/tabs.json").replace("ICON", icon.to_str().unwrap())
}
fn start(fakes: &Fakes) -> Menu {
    Menu::start(run, fakes.settings::<Settings>(serde_json::json!({
        "browser_ctl": fakes.program("ctl"), "hyprctl": fakes.program("hyprctl"), "windows": {"zen": "zen-class", "helium": "helium-class"},
    })))
}
fn rows(menu: &mut Menu) -> Vec<Row> { menu.find("rows", |message| match message { ToShell::Set(rows) => Some(rows), _ => None }) }
fn view(menu: &mut Menu) -> View { menu.find("a view", |message| match message { ToShell::View(view) => Some(*view), _ => None }) }
fn error(menu: &mut Menu) -> String { menu.find("an error", |message| match message { ToShell::Error(error) => Some(error.text), _ => None }) }
fn close(menu: &mut Menu) { menu.until("the menu closes", |message| matches!(message, ToShell::Close(_))); }
fn ids(rows: &[Row]) -> Vec<&str> { rows.iter().map(|row| row.id.as_str()).collect() }

#[test]
fn opens_at_once_and_shows_the_tabs_in_the_order_of_the_browser() {
    let fakes = fakes();
    fakes.answer("ctl", "list-pinned-tabs --json", Answer { wait: 1.0, ..tabs(&fakes).into() });
    let begin = Instant::now();
    let mut menu = start(&fakes);
    let first = view(&mut menu);
    assert!(first.busy && begin.elapsed() < Duration::from_millis(900));
    assert_eq!(first.placeholder.as_deref(), Some("Jump to Pinned Tab…"));
    let rows = rows(&mut menu);
    assert_eq!(ids(&rows), ["zen:12", "zen:13", "zen:14", "zen:15", "helium:9", "7"]);
    let shown: Vec<_> = rows.iter().map(|row| (row.title.as_str(), row.subtitle.as_deref().unwrap_or(""))).collect();
    assert_eq!(shown, [
        ("GitHub Pull Requests", "example.com  ·  Work"), ("Inbox (3)", "mail.example.org"), ("Calendar", "calendar.example.org"), ("Untitled", "Home"),
        ("Recipes", "recipes.example.net"), ("From somewhere", "plain.example.net"),
    ]);
    assert!(rows[0].icon.as_ref().unwrap().path.as_ref().unwrap().ends_with("icon.png"));
    assert_eq!(rows[1].icon.as_ref().unwrap().name.as_deref(), Some("web"));
    // The active tab is not marked
    assert!(rows.iter().all(|row| row.state.is_empty()));
    let after = view(&mut menu);
    assert_eq!((after.busy, after.status), (false, None));
    menu.end();
    assert!(fakes.calls("hyprctl").is_empty() && fakes.calls("notify").is_empty());
}

#[test]
fn typed_text_gives_the_best_first_also_before_the_tabs_are_there() {
    let fakes = fakes();
    fakes.answer("ctl", "list-pinned-tabs", Answer { wait: 0.2, ..tabs(&fakes).into() });
    let mut menu = start(&fakes);
    view(&mut menu);
    menu.query("ghpr");
    assert!(rows(&mut menu).is_empty());
    assert_eq!(ids(&rows(&mut menu)), ["zen:12"]);
    // In the URL
    menu.query("soup");
    assert_eq!(ids(&rows(&mut menu)), ["helium:9"]);
    menu.query("re");
    assert_eq!(rows(&mut menu)[0].title, "Recipes");
    menu.query("zebra");
    assert!(rows(&mut menu).is_empty());
    // Not that nothing is pinned
    assert!(menu.log().iter().rfind(|line| line.contains(r#""view""#)).unwrap().contains("No pinned tab with this name"));
    menu.query("");
    assert_eq!(rows(&mut menu).len(), 6);
    menu.end();
}

#[test]
fn the_window_of_the_browser_gets_the_focus_after_ours_is_gone() {
    let fakes = fakes();
    fakes.answer("ctl", "list-pinned-tabs", tabs(&fakes));
    let mut menu = start(&fakes);
    rows(&mut menu);
    fakes.answer("ctl", "focus-tab helium:9", Answer { wait: 0.1, ..Default::default() });
    menu.pick("helium:9");
    let busy = rows(&mut menu);
    assert_eq!(busy.iter().filter(|row| row.state == [State::Busy]).map(|row| row.id.as_str()).collect::<Vec<_>>(), ["helium:9"]);
    assert!(view(&mut menu).busy);
    // Not a second one meanwhile
    menu.pick("zen:12");
    close(&mut menu);
    assert_eq!(fakes.calls("ctl").len(), 2);
    assert_eq!(fakes.calls("ctl")[1].args, ["focus-tab", "helium:9"]);
    assert!(fakes.calls("hyprctl").is_empty());
    menu.closed(Reason::Picked);
    menu.end();
    assert_eq!(fakes.calls("hyprctl")[0].args, ["dispatch", "hl.dsp.focus({ window = 'class:^(helium-class)$' })"]);
    assert!(fakes.calls("notify").is_empty());
}

#[test]
fn a_tab_without_a_known_browser_has_no_window() {
    let fakes = fakes();
    fakes.answer("ctl", "list-pinned-tabs", tabs(&fakes));
    let mut menu = start(&fakes);
    rows(&mut menu);
    menu.pick("7");
    close(&mut menu);
    menu.end();
    assert!(fakes.calls("hyprctl").is_empty());
}

#[test]
fn enter_before_the_rows_for_the_last_key() {
    let fakes = fakes();
    fakes.answer("ctl", "list-pinned-tabs", tabs(&fakes));
    let mut menu = start(&fakes);
    rows(&mut menu);
    // Still selected is the first row of all, and there was no `query` for this text yet
    menu.act("zen:12", "", "recip");
    close(&mut menu);
    menu.end();
    assert_eq!(fakes.calls("ctl")[1].args, ["focus-tab", "helium:9"]);

    let mut menu = start(&fakes);
    rows(&mut menu);
    menu.act("zen:12", "", "zebra");
    // And one that fits to the text, but is not the best
    menu.query("example");
    rows(&mut menu);
    menu.act("zen:14", "", "example");
    close(&mut menu);
    menu.end();
    assert_eq!(fakes.calls("ctl")[3].args, ["focus-tab", "zen:14"]);
}

#[test]
fn a_tab_that_is_gone() {
    let fakes = fakes();
    fakes.answer("ctl", "list-pinned-tabs", tabs(&fakes));
    fakes.answer("ctl", "focus-tab", Answer { code: 1, err: "no such tab".into(), ..Default::default() });
    let mut menu = start(&fakes);
    rows(&mut menu);
    fakes.answer("ctl", "list-pinned-tabs", r#"{"ok": true, "browsers": [{"browser": "zen", "ok": true}], "tabs": [{"id": 14, "browser": "zen", "label": "Calendar"}]}"#);
    menu.pick("zen:12");
    assert_eq!(error(&mut menu), "Failed to switch to tab zen:12");
    // The list is asked again
    assert_eq!(ids(&rows(&mut menu)), ["zen:14"]);
    assert!(!view(&mut menu).busy);
    menu.end();
    assert!(fakes.calls("notify").is_empty() && fakes.calls("hyprctl").is_empty());
}

#[test]
fn a_failure_after_the_window_is_gone_is_a_notification() {
    let fakes = fakes();
    fakes.answer("ctl", "list-pinned-tabs", tabs(&fakes));
    fakes.answer("ctl", "focus-tab", Answer { code: 1, wait: 0.2, ..Default::default() });
    let mut menu = start(&fakes);
    rows(&mut menu);
    menu.pick("zen:12");
    menu.closed(Reason::Cancelled);
    menu.end();
    let expected = ["-u", "low", "-n", "nix-mascot-panicked", "-h", "string:synchronous:rofi-pinned-tabs", "-t", "2500", "-e", "--", "Pinned Tabs", "Failed to switch to tab zen:12"];
    assert_eq!(fakes.wait("notify", 1)[0].args, expected);
    assert!(fakes.calls("hyprctl").is_empty());
}

#[test]
fn nothing_pinned_and_no_browser() {
    let fakes = fakes();
    fakes.answer("ctl", "list-pinned-tabs", NONE);
    let mut menu = start(&fakes);
    assert!(rows(&mut menu).is_empty());
    let page = view(&mut menu);
    assert_eq!((page.busy, page.empty.as_deref()), (false, Some("No pinned tabs found.")));
    menu.end();
    for (answer, expected) in [
        // As it does it: JSON, and exit code 1
        (Answer { code: 1, ..r#"{"ok": false, "code": "NO_BRIDGE", "error": "No running browser with the NixOS Integration extension is connected."}"#.into() }, "No running browser with the NixOS Integration extension is connected."),
        (r#"{"ok": true, "browsers": [{"browser": "zen", "ok": false}, {"browser": "helium", "ok": false, "error": "It is asleep"}], "tabs": []}"#.into(), "It is asleep"),
        (r#"{"ok": true, "browsers": [{"browser": "zen", "ok": false}], "tabs": []}"#.into(), "Failed to query pinned tabs from browser"),
        (r#"{"ok": false, "error": "1234567890 1234567890 1234567890 1234567890 1234567890 1234567890 1234567890 1234567890"}"#.into(), "1234567890 1234567890 1234567890 1234567890 1234567890 1234567890 1234567890 12…"),
        ("oops".into(), "No browser connected to nixos-browser-ctl"),
        ("".into(), "No browser connected to nixos-browser-ctl"),
    ] {
        fakes.answer("ctl", "list-pinned-tabs", answer);
        let mut menu = start(&fakes);
        assert_eq!(error(&mut menu), expected);
        menu.end();
    }
    assert!(fakes.calls("notify").is_empty());
}

#[test]
fn one_of_two_browsers_is_silent() {
    let fakes = fakes();
    fakes.answer("ctl", "list-pinned-tabs", r#"{"ok": true, "browsers": [{"browser": "zen", "ok": true}, {"browser": "helium", "browserName": "Helium", "ok": false}], "tabs": [{"id": 1, "browser": "zen", "label": "A"}]}"#);
    let mut menu = start(&fakes);
    assert_eq!(rows(&mut menu).len(), 1);
    assert_eq!(view(&mut menu).status.as_deref(), Some("No answer from Helium"));
    menu.end();
}

#[test]
fn a_browser_that_hangs() {
    let fakes = fakes();
    fakes.answer("ctl", "list-pinned-tabs", Answer { wait: 30.0, ..NONE.into() });
    let begin = Instant::now();
    let mut menu = start(&fakes);
    assert_eq!(error(&mut menu), "The browser did not answer in time");
    assert!(begin.elapsed() < Duration::from_secs(6));
    menu.end();
}
