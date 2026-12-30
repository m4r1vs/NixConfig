#![cfg(feature = "nightlight")]
use menus::{
    common::test::{Answer, Fakes, Menu, fakes},
    nightlight::*,
};
use wayland_shell_protocol::{Input, Reason, Row, State, ToShell, View, When};

const MANUAL: &str = "manual 4200 85 3800 100 -12.4 Night\n";

fn curve_line() -> String {
    let kelvins = (0..96)
        .map(|i| {
            if (28..76).contains(&i) {
                "6000"
            } else {
                "3800"
            }
        })
        .collect::<Vec<_>>()
        .join(" ");
    format!("420 1140 {kelvins}\n")
}

fn start(fakes: &Fakes) -> Menu {
    Menu::start(
        run,
        fakes.settings::<Settings>(
            serde_json::json!({"nightlight": fakes.program("nightlight"), "day_temperature": 6000}),
        ),
    )
}
fn status(menu: &mut Menu) -> View {
    menu.find("the status", |m| match m {
        ToShell::View(view) if view.status.is_some() && !view.busy => Some(*view),
        _ => None,
    })
}
fn set(menu: &mut Menu) -> Vec<Row> {
    menu.find("the rows again", |m| match m {
        ToShell::Set(rows) => Some(rows),
        _ => None,
    })
}
fn columns(menu: &mut Menu) -> u8 {
    menu.find("the page", |m| match m {
        ToShell::View(view) => Some(view.columns),
        _ => None,
    })
}
fn titles(rows: &[Row]) -> Vec<&str> {
    rows.iter().map(|r| r.title.as_str()).collect()
}
fn closes(menu: &mut Menu) {
    menu.until("the menu closes", |m| matches!(m, ToShell::Close(_)));
}
fn calls(fakes: &Fakes) -> Vec<String> {
    fakes
        .calls("nightlight")
        .into_iter()
        .map(|c| c.args.join(" "))
        .collect()
}
fn runs(fakes: &Fakes) -> Vec<String> {
    calls(fakes)
        .into_iter()
        .filter(|a| a != "status" && a != "curve")
        .collect()
}

#[test]
fn the_rows_are_there_before_the_values() {
    let fakes = fakes();
    fakes.answer(
        "nightlight",
        "status",
        Answer {
            out: MANUAL.into(),
            wait: 0.3,
            ..Default::default()
        },
    );
    let mut menu = start(&fakes);
    let view = menu.find("the page", |m| match m {
        ToShell::View(view) => Some(*view),
        _ => None,
    });
    assert_eq!(
        (
            view.input,
            view.columns,
            view.follow,
            view.placeholder.as_deref()
        ),
        (Input::Query, 2, true, Some("Preset, Kelvin or %…"))
    );
    // Without it the shell sends no Enter while there is no row, also not one that comes before the rows for a new text
    let other = view.other.unwrap();
    assert_eq!(
        (other.when, other.label.as_str()),
        (
            When::Nomatch,
            "Type a preset, a temperature like 3400K or a brightness like 85%"
        )
    );
    let rows = menu.find("the rows", |m| match m {
        ToShell::Rows(rows) => Some(rows),
        _ => None,
    });
    let seen: Vec<_> = rows
        .iter()
        .map(|r| {
            (
                r.id.as_str(),
                r.title.as_str(),
                r.hint.as_deref().unwrap_or("-"),
                r.icon.as_ref().unwrap().name.as_deref().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        seen,
        [
            ("auto", "Auto", "-", "all-day"),
            ("off", "Off", "6000K", "light-off"),
            ("set 5000", "Mild", "5000K", "dusk"),
            ("set 4200", "Warm", "4200K", "evening"),
            ("set 3800", "Night", "3800K", "night"),
            ("set 2800", "Candle", "2800K", "candle"),
            ("step -300", "Warmer", "−300K", "brighter"),
            ("step 300", "Cooler", "+300K", "darker"),
            ("gamma 85", "Dim", "85%", "dim"),
            ("gamma 100", "Full", "100%", "brighter"),
        ]
    );
    assert!(rows.iter().all(|r| !r.state.contains(&State::Active)));
    let after = status(&mut menu);
    assert_eq!(
        (after.status.as_deref(), after.select.as_deref()),
        (Some("Manual · 4200K · 85%"), Some("set 4200"))
    );
    let mut updates = (0..10)
        .map(|_| {
            menu.find("the values", |m| match m {
                ToShell::Update(update) => Some(update),
                _ => None,
            })
        })
        .collect::<Vec<_>>();
    updates.retain(|u| u.id == "auto" || u.state.as_ref().unwrap().contains(&State::Active));
    assert_eq!(
        updates
            .iter()
            .map(|u| (u.id.as_str(), u.hint.as_deref().unwrap()))
            .collect::<Vec<_>>(),
        [("auto", "3800K"), ("set 4200", "4200K")]
    );
    menu.end();
    assert!(runs(&fakes).is_empty());
}

#[test]
fn what_the_field_says() {
    for (line, wanted) in [
        (
            "auto 3950 100 3950 100 -2.5 Twilight",
            "Auto · 3950K · Twilight, Sun −2.5°",
        ),
        (
            "auto 6000 100 6000 100 31.0 Day",
            "Auto · 6000K · Day, Sun 31.0°",
        ),
        ("off 6000 100 3800 100 -12.4 Night", "Off · 6000K"),
        ("odd 5000 100 3800 100 -12.4 Night", "5000K"),
    ] {
        let fakes = fakes();
        fakes.answer("nightlight", "status", line);
        let mut menu = start(&fakes);
        assert_eq!(status(&mut menu).status.as_deref(), Some(wanted));
        menu.end();
    }
}

#[test]
fn selects_currently_active_row_on_open() {
    for (line, expected) in [
        ("manual 4200 85 3800 100 -12.4 Night", Some("set 4200")),
        ("off 6000 100 3800 100 -12.4 Night", Some("off")),
        ("auto 3800 100 3800 100 -12.4 Night", Some("auto")),
        ("manual 3400 85 3800 100 -12.4 Night", None),
    ] {
        let fakes = fakes();
        fakes.answer("nightlight", "status", line);
        let mut menu = start(&fakes);
        let view = status(&mut menu);
        assert_eq!(view.select.as_deref(), expected, "{line}");
        // Echoing the programmatic opening selection must not trigger `try` or `sync`
        if let Some(id) = expected {
            menu.select(id);
        } else {
            menu.select("auto");
        }
        menu.end();
        assert!(
            runs(&fakes).is_empty(),
            "unexpected calls for {line}: {:?}",
            runs(&fakes)
        );
    }
}

#[test]
fn live_try_on_selection_move_and_restore_sync_on_cancel() {
    let fakes = fakes();
    fakes.answer("nightlight", "status", MANUAL);
    fakes.answer("nightlight", "curve", curve_line());
    let mut menu = start(&fakes);
    let view = status(&mut menu);
    assert_eq!(view.select.as_deref(), Some("set 4200"));
    // Shell echoes programmatic selection on open -> no `try`
    menu.select("set 4200");
    // Moving to Candle triggers `nightlight try 2800 85`
    menu.select("set 2800");
    fakes.wait("nightlight", 3);
    // Moving to Off triggers `nightlight try 6000 100`
    menu.select("off");
    // Wait until both `try` calls have run
    let end = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while !runs(&fakes).iter().any(|c| c == "try 6000 100") {
        assert!(
            std::time::Instant::now() < end,
            "waited for try 6000 100, got {:?}",
            runs(&fakes)
        );
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    // Cancelling restores the monitor via `nightlight sync`
    menu.closed(Reason::Cancelled);
    menu.end();
    let seen = runs(&fakes);
    assert_eq!(seen.last().map(String::as_str), Some("sync"), "{seen:?}");
    assert!(seen.iter().any(|c| c == "try 2800 85"), "{seen:?}");
    assert!(seen.iter().any(|c| c == "try 6000 100"), "{seen:?}");
}

#[test]
fn no_sync_when_choice_is_picked_and_kept() {
    let fakes = fakes();
    fakes.answer("nightlight", "status", MANUAL);
    fakes.answer("nightlight", "curve", curve_line());
    let mut menu = start(&fakes);
    status(&mut menu);
    menu.select("set 4200");
    menu.select("set 2800");
    let end = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while !runs(&fakes).iter().any(|c| c == "try 2800 85") {
        assert!(std::time::Instant::now() < end, "waited for try 2800 85");
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    menu.pick("set 2800");
    closes(&mut menu);
    menu.end();
    let seen = runs(&fakes);
    assert_eq!(seen, ["try 2800 85", "set 2800"]);
    assert!(!seen.iter().any(|c| c == "sync"));
}

#[test]
fn restore_syncs_after_step_followed_by_unkept_move() {
    let fakes = fakes();
    fakes.answer("nightlight", "status", MANUAL);
    let mut menu = start(&fakes);
    status(&mut menu);
    menu.select("set 4200");
    // Step commits and refreshes status; second status must NOT hijack selection
    fakes.answer(
        "nightlight",
        "status",
        "manual 3800 85 3800 100 -12.4 Night",
    );
    menu.pick("step -300");
    let after = menu.find("refreshed status after step", |m| match m {
        ToShell::View(v) if v.status.as_deref() == Some("Manual · 3800K · 85%") && !v.busy => {
            Some(*v)
        }
        _ => None,
    });
    assert_eq!(after.select.as_deref(), None);
    // Preview another row after the committed step, then cancel -> must `sync` back to 3800K
    menu.select("set 2800");
    let end = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while !runs(&fakes).iter().any(|c| c == "try 2800 85") {
        assert!(std::time::Instant::now() < end, "waited for try 2800 85");
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    menu.closed(Reason::Cancelled);
    menu.end();
    assert_eq!(runs(&fakes), ["step -300", "try 2800 85", "sync"]);
}

#[test]
fn solar_curve_renders_and_updates_with_selection_and_typed_value() {
    let fakes = fakes();
    fakes.answer("nightlight", "status", MANUAL);
    fakes.answer("nightlight", "curve", curve_line());
    let mut menu = start(&fakes);

    // Initial curve renders for the active Warm row (4200K · 85%)
    let warm = menu.find("warm curve", |m| match m {
        ToShell::View(v)
            if v.body.as_ref().and_then(|b| b.caption.as_deref())
                == Some("Warm · until you change it") =>
        {
            Some(*v)
        }
        _ => None,
    });
    let warm_body = warm.body.unwrap();
    assert_eq!(warm_body.text.as_deref(), Some("4200K · 85%"));
    let warm_chart = warm_body.chart.unwrap();
    assert_eq!(warm_chart.line.len(), 145);
    assert!((warm_chart.now - 0.25).abs() < 1e-6);
    assert_eq!(warm_chart.marks.len(), 2);
    assert!(
        warm_chart
            .marks
            .iter()
            .any(|m| m.text.starts_with("Sunrise "))
    );
    assert!(
        warm_chart
            .marks
            .iter()
            .any(|m| m.text.starts_with("Sunset "))
    );
    let expected_warm = (4200.0 - 1800.0) / (6000.0 - 1800.0);
    assert!((warm_chart.line[36] - expected_warm).abs() < 1e-6);
    assert!((*warm_chart.line.last().unwrap() - expected_warm).abs() < 1e-6);

    // Moving to Auto follows the sun (future reaches day temperature 1.0)
    menu.select("set 4200");
    menu.select("auto");
    let auto = menu.find("auto curve", |m| match m {
        ToShell::View(v)
            if v.body.as_ref().and_then(|b| b.caption.as_deref())
                == Some("Auto · follows the sun") =>
        {
            Some(*v)
        }
        _ => None,
    });
    let auto_body = auto.body.unwrap();
    assert_eq!(auto_body.text.as_deref(), Some("3800K"));
    let auto_chart = auto_body.chart.unwrap();
    assert!(
        auto_chart.line[36..]
            .iter()
            .any(|&v| (v - 1.0).abs() < 1e-6)
    );

    // Moving to Off holds flat at 6000K (1.0)
    menu.select("off");
    let off = menu.find("off curve", |m| match m {
        ToShell::View(v)
            if v.body.as_ref().and_then(|b| b.caption.as_deref())
                == Some("Off · until you change it") =>
        {
            Some(*v)
        }
        _ => None,
    });
    let off_body = off.body.unwrap();
    assert_eq!(off_body.text.as_deref(), Some("6000K"));
    assert!(
        off_body.chart.unwrap().line[36..]
            .iter()
            .all(|&v| (v - 1.0).abs() < 1e-6)
    );

    // Typing a custom value updates the chart preview without calling `try`
    menu.query("3400K");
    let custom = menu.find("typed curve", |m| match m {
        ToShell::View(v)
            if v.body.as_ref().and_then(|b| b.text.as_deref()) == Some("3400K · 85%") =>
        {
            Some(*v)
        }
        _ => None,
    });
    assert_eq!(
        custom.body.unwrap().caption.as_deref(),
        Some("Manual · until you change it")
    );
    menu.end();
}

#[test]
fn presets_and_typed_values_close() {
    for (typed, id, wanted) in [
        ("", "auto", "auto"),
        ("", "off", "off"),
        ("", "set 2800", "set 2800"),
        ("85", "value", "gamma 85"),
        ("3400K", "value", "set 3400"),
        ("9000", "value", "set 6000"),
        // Enter was faster than the answer to the last key
        ("300", "off", "set 1500"),
        ("100", "auto", "gamma 100"),
        ("ni", "auto", "set 3800"),
    ] {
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
    assert_eq!(
        (rows[0].id.as_str(), rows[0].title.as_str(), rows.len()),
        ("value", "Set 1500K", 1)
    );
    assert_eq!(columns(&mut menu), 1);
    menu.query("frost");
    assert!(set(&mut menu).is_empty());
    assert_eq!(columns(&mut menu), 2);
    menu.act("", "open", "frost");
    // A row of the page from before the last key
    menu.act("value", "open", "frost");
    menu.query("");
    let rows = set(&mut menu);
    assert_eq!(
        (
            rows.len(),
            rows[0].hint.as_deref(),
            rows[3].state.as_slice()
        ),
        (10, Some("3800K"), [State::Active].as_slice())
    );
    menu.end();
    assert!(runs(&fakes).is_empty());
}

#[test]
fn enter_can_come_before_the_rows_for_a_new_text() {
    for (typed, wanted) in [
        ("85", "gamma 85"),
        ("3400K", "set 3400"),
        ("wa", "set 4200"),
    ] {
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
    fakes.answer(
        "nightlight",
        "step",
        Answer {
            wait: 0.3,
            ..Default::default()
        },
    );
    let mut menu = start(&fakes);
    status(&mut menu);
    fakes.answer(
        "nightlight",
        "status",
        "manual 3300 85 3800 100 -12.4 Night",
    );
    for _ in 0..3 {
        menu.pick("step -300")
    }
    menu.pick("gamma 85");
    menu.pick("gamma 100");
    assert_eq!(
        status(&mut menu).status.as_deref(),
        Some("Manual · 3300K · 85%")
    );
    assert!(!menu.log().iter().any(|line| line.contains("close")));
    // The second and the third are one, as they waited
    assert_eq!(runs(&fakes), ["step -300", "step -600", "gamma 100"]);
    menu.end();
}

#[test]
fn a_failure_is_said_and_the_page_stays() {
    let fakes = fakes();
    fakes.answer("nightlight", "status", MANUAL);
    for (args, wait) in [("off", 0.0), ("step", 0.2)] {
        fakes.answer(
            "nightlight",
            args,
            Answer {
                code: 1,
                wait,
                ..Default::default()
            },
        )
    }
    let mut menu = start(&fakes);
    status(&mut menu);
    for id in ["off", "step 300"] {
        menu.pick(id);
        menu.until(
            "the error",
            |m| matches!(m, ToShell::Error(error) if error.text == "Night Light is not running"),
        );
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
    assert_eq!(
        fakes.wait("notify", 1)[0].args,
        [
            "-u",
            "critical",
            "-n",
            "nix-mascot-confused",
            "--",
            "Night Light is not running",
            ""
        ]
    );
}

#[test]
fn an_answer_that_makes_no_sense() {
    let fakes = fakes();
    fakes.answer(
        "nightlight",
        "status",
        Answer {
            err: "no".into(),
            code: 1,
            ..Default::default()
        },
    );
    let mut menu = start(&fakes);
    menu.until("the error", |m| matches!(m, ToShell::Error(_)));
    menu.pick("set 5000");
    closes(&mut menu);
    menu.end();
}

#[test]
fn what_was_pressed_is_done_after_the_window() {
    let fakes = fakes();
    fakes.answer(
        "nightlight",
        "step",
        Answer {
            wait: 0.2,
            ..Default::default()
        },
    );
    let mut menu = start(&fakes);
    menu.until("the rows", |m| matches!(m, ToShell::Rows(_)));
    menu.pick("step -300");
    menu.pick("gamma 85");
    menu.closed(Reason::Cancelled);
    menu.end();
    assert_eq!(runs(&fakes), ["step -300", "gamma 85"]);
}
