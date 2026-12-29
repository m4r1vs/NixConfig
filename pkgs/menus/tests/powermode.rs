#![cfg(feature = "powermode")]
use menus::{common::test::{Answer, Fakes, Menu, fakes}, powermode::*};
use std::{fs, time::Duration};
use wayland_shell_protocol::{Reason, Row, State, ToShell, View, When};

fn start(fakes: &Fakes) -> Menu {
    let supplies = fakes.dir().join("supplies");
    fs::create_dir_all(supplies.join("BAT0")).unwrap();
    fs::write(supplies.join("BAT0/capacity"), "80\n").unwrap();
    fs::write(supplies.join("BAT0/status"), "Discharging\n").unwrap();
    Menu::start(run, fakes.settings::<Settings>(serde_json::json!({"powermode": fakes.program("powermode"), "power_supply": supplies})))
}
/// The next rows that come after an answer
fn set(menu: &mut Menu) -> Vec<Row> { menu.find("the rows again", |m| match m { ToShell::Set(rows) => Some(rows), _ => None }) }
fn idle(menu: &mut Menu) -> View { menu.find("a page that is not busy", |m| match m { ToShell::View(view) if !view.busy => Some(*view), _ => None }) }
fn active(rows: &[Row]) -> Vec<&str> { rows.iter().filter(|r| r.state.contains(&State::Active)).map(|r| r.title.as_str()).collect() }
fn runs(fakes: &Fakes) -> Vec<String> { fakes.calls("powermode").into_iter().map(|c| c.args.join(" ")).filter(|a| a != "query").collect() }

#[test]
fn the_tiles_are_there_before_the_mode_is_known() {
    let fakes = fakes();
    fakes.answer("powermode", "query", Answer { out: "balanced\n".into(), wait: 0.3, ..Default::default() });
    let mut menu = start(&fakes);
    let first = idle(&mut menu);
    assert_eq!((first.placeholder.as_deref(), first.columns, first.select.as_deref()), (Some("Power Mode…"), 4, Some("current")));
    let rows = menu.find("the tiles", |m| match m { ToShell::Rows(rows) => Some(rows), _ => None });
    assert_eq!(rows.iter().map(|r| (r.title.as_str(), r.icon.as_ref().unwrap().name.as_deref().unwrap())).collect::<Vec<_>>(), [("Performance", "performance"), ("Auto", "balanced"), ("Light", "power-saver"), ("Very Light", "very-light")]);
    assert!(rows.iter().all(|r| r.hint.is_none() && r.state.is_empty() && r.id != "current"));
    let rows = set(&mut menu);
    assert_eq!((active(&rows), rows[1].id.as_str(), rows[1].hint.as_deref()), (vec!["Auto"], "current", Some("Active")));
    menu.end();
    assert!(runs(&fakes).is_empty());
}

#[test]
fn the_battery_is_in_the_field() {
    let fakes = fakes();
    fakes.answer("powermode", "query", "very-light\n");
    let mut menu = start(&fakes);
    let view = menu.find("the battery", |m| match m { ToShell::View(view) if view.status.is_some() => Some(*view), _ => None });
    assert_eq!((view.status.as_deref(), view.icon.unwrap().name.as_deref()), (Some("80% · Discharging"), Some("battery-80")));
    menu.end();
}

#[test]
fn each_mode_is_set_by_its_own_word() {
    for (query, id, title, wanted) in [("balanced", "performance", "Auto", "performance"), ("performance", "auto", "Performance", "auto"), ("performance", "light", "Performance", "light"), ("performance", "very-light", "Performance", "very-light"),
        // The one that is on, once more
        ("power-saver", "current", "Light", "light")] {
        let fakes = fakes();
        fakes.answer("powermode", "query", query);
        let mut menu = start(&fakes);
        assert_eq!(active(&set(&mut menu)), [title]);
        menu.pick(id);
        menu.until("the menu closes", |m| matches!(m, ToShell::Close(_)));
        menu.end();
        assert_eq!(runs(&fakes), [wanted]);
        assert!(fakes.calls("notify").is_empty());
    }
}

#[test]
fn text_without_a_tile_says_so_and_does_nothing() {
    let fakes = fakes();
    fakes.answer("powermode", "query", "balanced");
    let mut menu = start(&fakes);
    let other = idle(&mut menu).other.unwrap();
    assert_eq!((other.when, other.label.as_str()), (When::Nomatch, "No power mode with this name"));
    set(&mut menu);
    menu.act("", &other.id, "xyzß");
    menu.act("", &other.id, "current");
    menu.end();
    assert!(runs(&fakes).is_empty());
}

#[test]
fn a_failure_is_said_and_can_be_tried_again() {
    let fakes = fakes();
    fakes.answer("powermode", "query", "balanced");
    fakes.answer("powermode", "light", Answer { code: 1, wait: 0.2, ..Default::default() });
    let mut menu = start(&fakes);
    set(&mut menu);
    menu.pick("light");
    // Only one at a time
    menu.pick("performance");
    let rows = set(&mut menu);
    assert_eq!((rows[2].state.as_slice(), active(&rows)), ([State::Busy].as_slice(), vec!["Auto"]));
    assert!(set(&mut menu).iter().all(|r| !r.state.contains(&State::Busy)));
    menu.until("the error", |m| matches!(m, ToShell::Error(error) if error.text == "Could not change the power mode"));
    menu.pick("performance");
    menu.until("the menu closes", |m| matches!(m, ToShell::Close(_)));
    menu.end();
    assert_eq!(runs(&fakes), ["light", "performance"]);
    assert!(fakes.calls("notify").is_empty());
}

#[test]
fn without_the_daemon_no_mode_is_active() {
    let fakes = fakes();
    fakes.answer("powermode", "query", Answer { code: 1, ..Default::default() });
    let mut menu = start(&fakes);
    assert!(active(&set(&mut menu)).is_empty());
    menu.end();
    let log = |fakes: &Fakes| { let mut menu = start(fakes); menu.until("the reason", |m| matches!(m, ToShell::View(v) if v.status.as_deref() == Some("Power profiles are not available") && !v.busy)); menu.end() };
    log(&fakes);
}

#[test]
fn it_goes_on_after_the_window_and_says_if_it_failed() {
    let fakes = fakes();
    fakes.answer("powermode", "query", "balanced");
    fakes.answer("powermode", "very-light", Answer { wait: 0.4, ..Default::default() });
    fakes.answer("powermode", "light", Answer { code: 1, wait: 0.4, ..Default::default() });
    for (id, notes) in [("very-light", 0), ("light", 1)] {
        let mut menu = start(&fakes);
        set(&mut menu);
        menu.pick(id);
        menu.closed(Reason::Cancelled);
        menu.end();
        if notes > 0 { assert_eq!(fakes.wait("notify", notes)[0].args, ["-u", "critical", "-n", "nix-mascot-confused", "--", "Could not change the power mode", ""]) }
        assert_eq!(fakes.calls("notify").len(), notes);
    }
    assert_eq!(runs(&fakes), ["very-light", "light"]);
}

#[test]
fn the_window_does_not_wait_for_services_that_stop() {
    let fakes = fakes();
    fakes.answer("powermode", "query", "balanced");
    fakes.answer("powermode", "very-light", Answer { wait: 4.0, ..Default::default() });
    let mut menu = start(&fakes);
    set(&mut menu);
    menu.pick("very-light");
    menu.until("the menu closes", |m| matches!(m, ToShell::Close(_)));
    menu.closed(Reason::Picked);
    assert_eq!(menu.next(Duration::from_millis(50)), None);
    menu.end();
}
