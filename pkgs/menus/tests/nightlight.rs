#![cfg(feature = "nightlight")]
use menus::{common::test::{Answer, Fakes, Menu, fakes}, nightlight::*};
use wayland_shell_protocol::{Input, Reason, Row, State, ToShell, View, When};

const MANUAL: &str = "manual 4200 85 3800 100 -12.4 Night\n";
fn start(fakes: &Fakes) -> Menu {
    Menu::start(run, fakes.settings::<Settings>(serde_json::json!({"nightlight": fakes.program("nightlight"), "day_temperature": 6000})))
}
fn status(menu: &mut Menu) -> View { menu.find("the status", |m| match m { ToShell::View(view) if view.status.is_some() && !view.busy => Some(*view), _ => None }) }
fn set(menu: &mut Menu) -> Vec<Row> { menu.find("the rows again", |m| match m { ToShell::Set(rows) => Some(rows), _ => None }) }
fn columns(menu: &mut Menu) -> u8 { menu.find("the page", |m| match m { ToShell::View(view) => Some(view.columns), _ => None }) }
fn titles(rows: &[Row]) -> Vec<&str> { rows.iter().map(|r| r.title.as_str()).collect() }
fn closes(menu: &mut Menu) { menu.until("the menu closes", |m| matches!(m, ToShell::Close(_))); }
fn runs(fakes: &Fakes) -> Vec<String> { fakes.calls("nightlight").into_iter().map(|c| c.args.join(" ")).filter(|a| a != "status").collect() }

#[test]
fn the_rows_are_there_before_the_values() {
    let fakes = fakes();
    fakes.answer("nightlight", "status", Answer { out: MANUAL.into(), wait: 0.3, ..Default::default() });
    let mut menu = start(&fakes);
    let view = menu.find("the page", |m| match m { ToShell::View(view) => Some(*view), _ => None });
    assert_eq!((view.input, view.columns, view.placeholder.as_deref()), (Input::Query, 2, Some("Preset, Kelvin or %…")));
    // Without it the shell sends no Enter while there is no row, also not one that comes before the rows for a new text
    let other = view.other.unwrap();
    assert_eq!((other.when, other.label.as_str()), (When::Nomatch, "Type a preset, a temperature like 3400K or a brightness like 85%"));
    let rows = menu.find("the rows", |m| match m { ToShell::Rows(rows) => Some(rows), _ => None });
    let seen: Vec<_> = rows.iter().map(|r| (r.id.as_str(), r.title.as_str(), r.hint.as_deref().unwrap_or("-"), r.icon.as_ref().unwrap().name.as_deref().unwrap())).collect();
    assert_eq!(seen, [
        ("auto", "Auto", "-", "all-day"), ("off", "Off", "6000K", "light-off"), ("set 5000", "Mild", "5000K", "dusk"), ("set 4200", "Warm", "4200K", "evening"), ("set 3800", "Night", "3800K", "night"),
        ("set 2800", "Candle", "2800K", "candle"), ("step -300", "Warmer", "−300K", "brighter"), ("step 300", "Cooler", "+300K", "darker"), ("gamma 85", "Dim", "85%", "dim"), ("gamma 100", "Full", "100%", "brighter"),
    ]);
    assert!(rows.iter().all(|r| !r.state.contains(&State::Active)));
    assert_eq!(status(&mut menu).status.as_deref(), Some("Manual · 4200K · 85%"));
    let mut updates = (0..10).map(|_| menu.find("the values", |m| match m { ToShell::Update(update) => Some(update), _ => None })).collect::<Vec<_>>();
    updates.retain(|u| u.id == "auto" || u.state.as_ref().unwrap().contains(&State::Active));
    assert_eq!(updates.iter().map(|u| (u.id.as_str(), u.hint.as_deref().unwrap())).collect::<Vec<_>>(), [("auto", "3800K"), ("set 4200", "4200K")]);
    menu.end();
    assert!(runs(&fakes).is_empty());
}

#[test]
fn what_the_field_says() {
    for (line, wanted) in [("auto 3950 100 3950 100 -2.5 Twilight", "Auto · 3950K · Twilight, Sun −2.5°"), ("auto 6000 100 6000 100 31.0 Day", "Auto · 6000K · Day, Sun 31.0°"), ("off 6000 100 3800 100 -12.4 Night", "Off · 6000K"), ("odd 5000 100 3800 100 -12.4 Night", "5000K")] {
        let fakes = fakes();
        fakes.answer("nightlight", "status", line);
        let mut menu = start(&fakes);
        assert_eq!(status(&mut menu).status.as_deref(), Some(wanted));
        menu.end();
    }
}

#[test]
fn presets_and_typed_values_close() {
    for (typed, id, wanted) in [("", "auto", "auto"), ("", "off", "off"), ("", "set 2800", "set 2800"), ("85", "value", "gamma 85"), ("3400K", "value", "set 3400"), ("9000", "value", "set 6000"),
        // Enter was faster than the answer to the last key
        ("300", "off", "set 1500"), ("100", "auto", "gamma 100"), ("ni", "auto", "set 3800")] {
        let fakes = fakes();
        fakes.answer("nightlight", "status", MANUAL);
        let mut menu = start(&fakes);
        menu.act(id, "open", typed);
        closes(&mut menu);
        menu.end();
        assert_eq!(runs(&fakes), [wanted], "{typed} {id}");
        assert!(fakes.calls("notify").is_empty());
    }
}

#[test]
fn it_searches_itself() {
    let fakes = fakes();
    fakes.answer("nightlight", "status", MANUAL);
    let mut menu = start(&fakes);
    status(&mut menu);
    menu.query("warm");
    assert_eq!(titles(&set(&mut menu)), ["Warm", "Warmer"]);
    menu.query("300");
    let rows = set(&mut menu);
    assert_eq!((rows[0].id.as_str(), rows[0].title.as_str(), rows.len()), ("value", "Set 1500K", 1));
    assert_eq!(columns(&mut menu), 1);
    menu.query("frost");
    assert!(set(&mut menu).is_empty());
    assert_eq!(columns(&mut menu), 2);
    menu.act("", "open", "frost");
    // A row of the page from before the last key
    menu.act("value", "open", "frost");
    menu.query("");
    let rows = set(&mut menu);
    assert_eq!((rows.len(), rows[0].hint.as_deref(), rows[3].state.as_slice()), (10, Some("3800K"), [State::Active].as_slice()));
    menu.end();
    assert!(runs(&fakes).is_empty());
}

#[test]
fn enter_can_come_before_the_rows_for_a_new_text() {
    for (typed, wanted) in [("85", "gamma 85"), ("3400K", "set 3400"), ("wa", "set 4200")] {
        let fakes = fakes();
        fakes.answer("nightlight", "status", MANUAL);
        let mut menu = start(&fakes);
        menu.query("frost");
        assert!(set(&mut menu).is_empty());
        // Nothing for `frost`, and it does not keep the next one from working
        menu.act("", "none", "frost");
        menu.act("", "none", typed);
        closes(&mut menu);
        menu.end();
        assert_eq!(runs(&fakes), [wanted], "{typed}");
    }
}

#[test]
fn a_step_stays_open_and_none_is_lost() {
    let fakes = fakes();
    fakes.answer("nightlight", "status", MANUAL);
    fakes.answer("nightlight", "step", Answer { wait: 0.3, ..Default::default() });
    let mut menu = start(&fakes);
    status(&mut menu);
    fakes.answer("nightlight", "status", "manual 3300 85 3800 100 -12.4 Night");
    for _ in 0..3 { menu.pick("step -300") }
    menu.pick("gamma 85");
    menu.pick("gamma 100");
    assert_eq!(status(&mut menu).status.as_deref(), Some("Manual · 3300K · 85%"));
    assert!(!menu.log().iter().any(|line| line.contains("close")));
    // The second and the third are one, as they waited
    assert_eq!(runs(&fakes), ["step -300", "step -600", "gamma 100"]);
    menu.end();
}

#[test]
fn a_failure_is_said_and_the_page_stays() {
    let fakes = fakes();
    fakes.answer("nightlight", "status", MANUAL);
    for (args, wait) in [("off", 0.0), ("step", 0.2)] { fakes.answer("nightlight", args, Answer { code: 1, wait, ..Default::default() }) }
    let mut menu = start(&fakes);
    status(&mut menu);
    for id in ["off", "step 300"] {
        menu.pick(id);
        menu.until("the error", |m| matches!(m, ToShell::Error(error) if error.text == "Night Light is not running"));
    }
    menu.pick("auto");
    closes(&mut menu);
    menu.end();
    assert!(fakes.calls("notify").is_empty());
    let mut menu = start(&fakes);
    status(&mut menu);
    menu.pick("step 300");
    menu.closed(Reason::Cancelled);
    menu.end();
    assert_eq!(fakes.wait("notify", 1)[0].args, ["-u", "critical", "-n", "nix-mascot-confused", "--", "Night Light is not running", ""]);
}

#[test]
fn an_answer_that_makes_no_sense() {
    let fakes = fakes();
    fakes.answer("nightlight", "status", Answer { err: "no".into(), code: 1, ..Default::default() });
    let mut menu = start(&fakes);
    menu.until("the error", |m| matches!(m, ToShell::Error(_)));
    menu.pick("set 5000");
    closes(&mut menu);
    menu.end();
}

#[test]
fn what_was_pressed_is_done_after_the_window() {
    let fakes = fakes();
    fakes.answer("nightlight", "step", Answer { wait: 0.2, ..Default::default() });
    let mut menu = start(&fakes);
    menu.until("the rows", |m| matches!(m, ToShell::Rows(_)));
    menu.pick("step -300");
    menu.pick("gamma 85");
    menu.closed(Reason::Cancelled);
    menu.end();
    assert_eq!(runs(&fakes), ["step -300", "gamma 85"]);
}
