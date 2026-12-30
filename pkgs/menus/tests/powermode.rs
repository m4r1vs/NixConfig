#![cfg(feature = "powermode")]
use menus::{
    common::{
        test::{Answer, Fakes, Menu, fakes},
        time,
    },
    powermode::*,
};
use serde_json::json;
use std::{fs, path::Path, time::Duration};
use wayland_shell_protocol::{Reason, Row, State, ToShell, View};

fn start(fakes: &Fakes) -> Menu {
    start_with(fakes, "80", "Discharging", None)
}

fn start_with(
    fakes: &Fakes,
    capacity: &str,
    status: &str,
    state_json: Option<serde_json::Value>,
) -> Menu {
    let supplies = fakes.dir().join("supplies");
    let _ = fs::remove_dir_all(&supplies);
    fs::create_dir_all(supplies.join("BAT0")).unwrap();
    fs::write(supplies.join("BAT0/capacity"), format!("{capacity}\n")).unwrap();
    fs::write(supplies.join("BAT0/status"), format!("{status}\n")).unwrap();
    let battery_state = state_json.map(|value| {
        let path = fakes.dir().join("state/battery.json");
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, serde_json::to_string(&value).unwrap()).unwrap();
        path
    });
    Menu::start(
        run,
        fakes.settings::<Settings>(json!({
            "powermode": fakes.program("powermode"),
            "power_supply": supplies,
            "battery_state": battery_state,
        })),
    )
}

fn start_desktop(fakes: &Fakes, state_path: &Path) -> Menu {
    let supplies = fakes.dir().join("supplies");
    let _ = fs::remove_dir_all(&supplies);
    fs::create_dir_all(supplies.join("ADP1")).unwrap();
    fs::write(supplies.join("ADP1/online"), "1\n").unwrap();
    Menu::start(
        run,
        fakes.settings::<Settings>(json!({
            "powermode": fakes.program("powermode"),
            "power_supply": supplies,
            "battery_state": state_path,
        })),
    )
}

/// The next rows that come after an answer
fn set(menu: &mut Menu) -> Vec<Row> {
    menu.find("the rows again", |m| match m {
        ToShell::Set(rows) => Some(rows),
        _ => None,
    })
}
fn idle(menu: &mut Menu) -> View {
    menu.find("a page that is not busy", |m| match m {
        ToShell::View(view) if !view.busy => Some(*view),
        _ => None,
    })
}
fn ready(menu: &mut Menu) -> View {
    menu.find("battery and mode ready", |m| match m {
        ToShell::View(view) if !view.busy && view.status.is_some() => Some(*view),
        _ => None,
    })
}
fn active(rows: &[Row]) -> Vec<&str> {
    rows.iter()
        .filter(|r| r.state.contains(&State::Active))
        .map(|r| r.title.as_str())
        .collect()
}
fn runs(fakes: &Fakes) -> Vec<String> {
    fakes
        .calls("powermode")
        .into_iter()
        .map(|c| c.args.join(" "))
        .filter(|a| a != "query")
        .collect()
}

#[test]
fn the_tiles_come_with_the_mode_that_is_on() {
    let fakes = fakes();
    fakes.answer(
        "powermode",
        "query",
        Answer {
            out: "balanced\n".into(),
            wait: 0.3,
            ..Default::default()
        },
    );
    let mut menu = start(&fakes);
    let first = idle(&mut menu);
    assert_eq!(
        (
            first.placeholder.as_deref(),
            first.columns,
            first.select.as_deref()
        ),
        (Some("Power Mode…"), 4, None)
    );
    // Enter that early must not set a mode. The first tile would be selected if there were any
    menu.pick("performance");
    menu.until("that it takes longer", |m| match m {
        ToShell::Set(_) | ToShell::Rows(_) => panic!("tiles without the mode"),
        m => matches!(m, ToShell::View(view) if view.busy),
    });
    let view = idle(&mut menu);
    assert_eq!(
        (view.select.as_deref(), view.other.is_none()),
        (Some("auto"), true)
    );
    let rows = set(&mut menu);
    assert_eq!(
        rows.iter()
            .map(|r| (
                r.title.as_str(),
                r.icon.as_ref().unwrap().name.as_deref().unwrap()
            ))
            .collect::<Vec<_>>(),
        [
            ("Performance", "performance"),
            ("Auto", "balanced"),
            ("Light", "power-saver"),
            ("Very Light", "very-light")
        ]
    );
    assert_eq!(
        (active(&rows), rows[1].hint.as_deref()),
        (vec!["Auto"], Some("Active"))
    );
    menu.end();
    assert!(runs(&fakes).is_empty());
}

#[test]
fn the_battery_is_in_the_field() {
    let fakes = fakes();
    fakes.answer("powermode", "query", "very-light\n");
    let mut menu = start(&fakes);
    let view = menu.find("the battery", |m| match m {
        ToShell::View(view) if view.status.is_some() => Some(*view),
        _ => None,
    });
    assert_eq!(
        (view.status.as_deref(), view.icon.unwrap().name.as_deref()),
        (Some("80% · Discharging"), Some("battery-80"))
    );
    menu.end();
}

#[test]
fn each_mode_is_set_by_its_own_word() {
    for (query, id, title, wanted) in [
        ("balanced", "performance", "Auto", "performance"),
        ("performance", "auto", "Performance", "auto"),
        ("performance", "light", "Performance", "light"),
        ("performance", "very-light", "Performance", "very-light"),
        // The one that is on, once more
        ("power-saver", "light", "Light", "light"),
    ] {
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
fn a_failure_is_said_and_can_be_tried_again() {
    let fakes = fakes();
    fakes.answer("powermode", "query", "balanced");
    fakes.answer(
        "powermode",
        "light",
        Answer {
            code: 1,
            wait: 0.2,
            ..Default::default()
        },
    );
    let mut menu = start(&fakes);
    set(&mut menu);
    menu.pick("light");
    // Only one at a time
    menu.pick("performance");
    let rows = set(&mut menu);
    assert_eq!(
        (rows[2].state.as_slice(), active(&rows)),
        ([State::Busy].as_slice(), vec!["Auto"])
    );
    assert!(
        set(&mut menu)
            .iter()
            .all(|r| !r.state.contains(&State::Busy))
    );
    menu.until(
        "the error",
        |m| matches!(m, ToShell::Error(error) if error.text == "Could not change the power mode"),
    );
    menu.pick("performance");
    menu.until("the menu closes", |m| matches!(m, ToShell::Close(_)));
    menu.end();
    assert_eq!(runs(&fakes), ["light", "performance"]);
    assert!(fakes.calls("notify").is_empty());
}

#[test]
fn without_the_daemon_no_mode_is_active() {
    let fakes = fakes();
    fakes.answer(
        "powermode",
        "query",
        Answer {
            code: 1,
            ..Default::default()
        },
    );
    let mut menu = start(&fakes);
    assert!(active(&set(&mut menu)).is_empty());
    menu.end();
    let log = |fakes: &Fakes| {
        let mut menu = start(fakes);
        menu.until("the reason", |m| matches!(m, ToShell::View(v) if v.status.as_deref() == Some("Power profiles are not available") && !v.busy));
        menu.end()
    };
    log(&fakes);
}

#[test]
fn it_goes_on_after_the_window_and_says_if_it_failed() {
    let fakes = fakes();
    fakes.answer("powermode", "query", "balanced");
    fakes.answer(
        "powermode",
        "very-light",
        Answer {
            wait: 0.4,
            ..Default::default()
        },
    );
    fakes.answer(
        "powermode",
        "light",
        Answer {
            code: 1,
            wait: 0.4,
            ..Default::default()
        },
    );
    for (id, notes) in [("very-light", 0), ("light", 1)] {
        let mut menu = start(&fakes);
        set(&mut menu);
        menu.pick(id);
        menu.closed(Reason::Cancelled);
        menu.end();
        if notes > 0 {
            assert_eq!(
                fakes.wait("notify", notes)[0].args,
                [
                    "-u",
                    "critical",
                    "-n",
                    "nix-mascot-confused",
                    "--",
                    "Could not change the power mode",
                    ""
                ]
            )
        }
        assert_eq!(fakes.calls("notify").len(), notes);
    }
    assert_eq!(runs(&fakes), ["very-light", "light"]);
}

#[test]
fn the_window_does_not_wait_for_services_that_stop() {
    let fakes = fakes();
    fakes.answer("powermode", "query", "balanced");
    fakes.answer(
        "powermode",
        "very-light",
        Answer {
            wait: 4.0,
            ..Default::default()
        },
    );
    let mut menu = start(&fakes);
    set(&mut menu);
    menu.pick("very-light");
    menu.until("the menu closes", |m| matches!(m, ToShell::Close(_)));
    menu.closed(Reason::Picked);
    assert_eq!(menu.next(Duration::from_millis(50)), None);
    menu.end();
}

#[test]
fn ac_and_charging_hide_chart_and_forecast() {
    let now = time::now();
    let rich_state = json!({
        "samples": [
            {"ts": now - 1800, "pct": 88.0, "mode": "auto", "charging": false},
            {"ts": now - 1200, "pct": 85.0, "mode": "auto", "charging": false},
            {"ts": now - 600, "pct": 82.0, "mode": "auto", "charging": false},
        ],
        "modes": {
            "auto": {"pct_per_hour": 16.0, "observed_secs": 3600},
            "light": {"pct_per_hour": 10.0, "observed_secs": 3600},
        }
    });

    for status in ["Charging", "Full", "Not charging"] {
        let fakes = fakes();
        fakes.answer("powermode", "query", "balanced\n");
        let mut menu = start_with(&fakes, "80", status, Some(rich_state.clone()));
        let view = ready(&mut menu);
        assert_eq!(
            (view.body.is_none(), view.follow),
            (true, false),
            "{status}"
        );
        let rows = set(&mut menu);
        assert_eq!(
            rows.iter().map(|r| r.hint.as_deref()).collect::<Vec<_>>(),
            [None, Some("Active"), None, None],
            "{status}"
        );
        menu.end();
    }

    // Desktop with AC adapter only
    let fakes = fakes();
    fakes.answer("powermode", "query", "balanced\n");
    let state_path = fakes.dir().join("state/battery.json");
    fs::create_dir_all(state_path.parent().unwrap()).unwrap();
    fs::write(&state_path, serde_json::to_string(&rich_state).unwrap()).unwrap();
    let mut menu = start_desktop(&fakes, &state_path);
    let view = ready(&mut menu);
    assert_eq!(
        (view.status.as_deref(), view.body.is_none(), view.follow),
        (Some("AC Power"), true, false)
    );
    let rows = set(&mut menu);
    assert_eq!(
        rows.iter().map(|r| r.hint.as_deref()).collect::<Vec<_>>(),
        [None, Some("Active"), None, None]
    );
    menu.end();
}

#[test]
fn fewer_than_two_discharging_samples_hides_chart() {
    let now = time::now();
    for state in [
        // Only 1 sample
        json!({"samples": [{"ts": now - 600, "pct": 82.0, "mode": "auto", "charging": false}], "modes": {}}),
        // Two samples separated by charging
        json!({
            "samples": [
                {"ts": now - 2400, "pct": 86.0, "mode": "auto", "charging": false},
                {"ts": now - 1200, "pct": 90.0, "mode": "auto", "charging": true},
                {"ts": now - 600, "pct": 82.0, "mode": "auto", "charging": false},
            ],
            "modes": {}
        }),
        // Two samples separated by a >25 min suspend gap
        json!({
            "samples": [
                {"ts": now - 3600, "pct": 86.0, "mode": "auto", "charging": false},
                {"ts": now - 600, "pct": 82.0, "mode": "auto", "charging": false},
            ],
            "modes": {}
        }),
    ] {
        let fakes = fakes();
        fakes.answer("powermode", "query", "balanced\n");
        let mut menu = start_with(&fakes, "80", "Discharging", Some(state));
        let view = ready(&mut menu);
        assert_eq!((view.body.is_none(), view.follow), (true, false));
        menu.end();
    }
}

#[test]
fn history_curve_without_fifteen_minutes_omits_forecast_and_tile_hours() {
    let now = time::now();
    let state = json!({
        "samples": [
            {"ts": now - 1200, "pct": 84.0, "mode": "auto", "charging": false},
            {"ts": now - 600, "pct": 82.0, "mode": "auto", "charging": false},
        ],
        "modes": {
            "auto": {"pct_per_hour": 12.0, "observed_secs": 600},
            "light": {"pct_per_hour": 8.0, "observed_secs": 899},
        }
    });
    let fakes = fakes();
    fakes.answer("powermode", "query", "balanced\n");
    let mut menu = start_with(&fakes, "80", "Discharging", Some(state));
    let view = menu.find("history-only chart", |m| match m {
        ToShell::View(v) if !v.busy && v.body.is_some() => Some(*v),
        _ => None,
    });
    assert!(view.follow);
    let body = view.body.unwrap();
    assert_eq!(
        (body.caption.as_deref(), body.text.as_deref()),
        (Some("Auto"), Some("80% · learning drain rate"))
    );
    let chart = body.chart.unwrap();
    // History only up to `now` (25 points for 4 h at 10-min step, no dashed forecast after `now`)
    assert_eq!((chart.now, chart.line.len()), (1.0, 25));
    assert!((chart.line[0] - 0.84).abs() < 1e-6);
    assert!((*chart.line.last().unwrap() - 0.80).abs() < 1e-6);
    assert!(
        chart
            .marks
            .iter()
            .any(|m| m.strong && m.text == "Now" && (m.at - 1.0).abs() < 1e-6)
    );

    // Tile hints must never fabricate hours below the 15-minute threshold
    let rows = set(&mut menu);
    assert_eq!(
        rows.iter().map(|r| r.hint.as_deref()).collect::<Vec<_>>(),
        [None, Some("Active"), None, None]
    );
    menu.end();
}

#[test]
fn observed_modes_show_forecast_tile_hours_and_update_on_select() {
    let now = time::now();
    let state = json!({
        "samples": [
            {"ts": now - 1800, "pct": 88.0, "mode": "auto", "charging": false},
            {"ts": now - 1200, "pct": 85.0, "mode": "auto", "charging": false},
            {"ts": now - 600, "pct": 82.0, "mode": "auto", "charging": false},
        ],
        "modes": {
            "performance": {"pct_per_hour": 25.0, "observed_secs": 300},
            "auto": {"pct_per_hour": 16.0, "observed_secs": 1800},
            "light": {"pct_per_hour": 10.0, "observed_secs": 2400},
        }
    });
    let fakes = fakes();
    fakes.answer(
        "powermode",
        "query",
        Answer {
            out: "balanced\n".into(),
            wait: 0.05,
            ..Default::default()
        },
    );
    let mut menu = start_with(&fakes, "80", "Discharging", Some(state));

    let view = menu.find("forecast chart for auto", |m| match m {
        ToShell::View(v) if !v.busy && v.body.as_ref().is_some_and(|b| b.chart.is_some()) => {
            Some(*v)
        }
        _ => None,
    });
    let auto_body = view.body.unwrap();
    assert_eq!(auto_body.caption.as_deref(), Some("Auto"));
    assert!(
        auto_body
            .text
            .as_deref()
            .unwrap()
            .starts_with("Lasts until about ")
    );
    let auto_chart = auto_body.chart.unwrap();
    assert_eq!(auto_chart.line.len(), 97);
    assert!((auto_chart.now - 0.25).abs() < 1e-6);
    assert!((auto_chart.line[24] - 0.80).abs() < 1e-6);
    // 80% / 16%/h = 5h = 300 min -> empty at index 24 + 30 = 54
    assert!(auto_chart.line[54] <= 1e-6 && auto_chart.line[53] > 0.0);

    // Tile hints: Performance (<15m) & Very Light (none) omit hours; Auto = 5 h; Light = 8 h
    let rows = set(&mut menu);
    assert_eq!(
        rows.iter().map(|r| r.hint.as_deref()).collect::<Vec<_>>(),
        [None, Some("Active · 5 h"), Some("8 h"), None]
    );

    // Selecting Light switches the forecast curve to the gentler 8h slope
    menu.select("light");
    let light_view = menu.find("forecast chart for light", |m| match m {
        ToShell::View(v) if v.body.as_ref().and_then(|b| b.caption.as_deref()) == Some("Light") => {
            Some(*v)
        }
        _ => None,
    });
    let light_chart = light_view.body.unwrap().chart.unwrap();
    assert_eq!(light_chart.line.len(), 97);
    assert!(
        light_chart.line[54] > 0.25,
        "light mode should still have charge left at +5h"
    );
    assert!(light_chart.marks[0].strong && light_chart.marks[0].at > auto_chart.marks[0].at);

    // Selecting Performance (< 15 min observed) falls back cleanly to history-only (never fabricates)
    menu.select("performance");
    let perf_view = menu.find("history-only chart for performance", |m| match m {
        ToShell::View(v)
            if v.body.as_ref().and_then(|b| b.caption.as_deref()) == Some("Performance") =>
        {
            Some(*v)
        }
        _ => None,
    });
    let perf_body = perf_view.body.unwrap();
    assert_eq!(perf_body.text.as_deref(), Some("80% · learning drain rate"));
    assert_eq!(
        (perf_body.chart.unwrap().now, perf_view.follow),
        (1.0, true)
    );

    menu.end();
}
