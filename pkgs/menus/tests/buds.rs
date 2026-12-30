#![cfg(feature = "buds")]
use menus::{buds::*, common::{prelude::*, test::{Answer, Fakes, Menu, fakes}}};
use serde_json::json;
use wayland_shell_protocol::ToShell;

const BUDS: &str = "00:00:5E:00:53:02";
const INFO: &str = "Device 00:00:5E:00:53:02 (public)\n\tAlias: Test Buds\n\tConnected: yes\n\tBattery Percentage: 0x50 (80)\n";
const CHARGES: &str = r#"{"BatteryLeft": 80, "BatteryRight": 75, "BatteryCase": -1, "Name": "x"}"#;
const ACTIONS: &str = "AmbientToggle: Toggle ambient sound\nAncToggle: Toggle noise cancelling\nConnect: Connect\nLockTouchpadToggle: Toggle noise cancelling\n";

struct Buds { fakes: Fakes, menu: Menu }
/// The buds are connected and the default output, and the app runs and knows them
fn start(prepare: impl Fn(&Fakes)) -> Buds {
    let fakes = fakes();
    fakes.answer("bluetoothctl", "devices", "Device 00:00:5E:00:53:01 Keyboard\nDevice 00:00:5E:00:53:02 Test Buds\n");
    fakes.answer("bluetoothctl", &format!("info {BUDS}"), INFO);
    fakes.answer("pw-dump", "", include_str!("fixtures/buds/pw-dump.json"));
    fakes.answer("pw-metadata", "-n default 0 default.audio.sink", "Found \"default\" metadata 41\nupdate: id:0 key:'default.audio.sink' value:'{\"name\":\"bluez_output.test\"}' type:'Spa:String:JSON'\n");
    fakes.answer("app", "device --get-all --json", CHARGES);
    fakes.answer("app", "action --list", ACTIONS);
    prepare(&fakes);
    let menu = Menu::start(run, fakes.settings::<Settings>(json!({
        "device": "00:00:5e:00:53:02", "bluetoothctl": fakes.program("bluetoothctl"), "pw_dump": fakes.program("pw-dump"), "pw_metadata": fakes.program("pw-metadata"),
        "busctl": fakes.program("busctl"), "systemctl": fakes.program("systemctl"), "galaxy_buds": fakes.program("app"), "connect": fakes.program("connect"),
    })));
    Buds { fakes, menu }
}
fn failing(code: i32, err: &str) -> Answer { Answer { code, err: err.into(), ..Default::default() } }
fn no_app(fakes: &Fakes) { fakes.answer("busctl", "", failing(1, "no such name")) }
fn away(fakes: &Fakes) { fakes.answer("bluetoothctl", &format!("info {BUDS}"), "\tAlias: Test Buds\n\tConnected: no\n") }

/// Fake programs that have not ended
fn running(fakes: &Fakes) -> Vec<String> {
    let all = std::fs::read_dir("/proc").unwrap().filter_map(|process| std::fs::read_to_string(process.ok()?.path().join("cmdline")).ok());
    all.filter(|command| command.contains(&format!("{}/", fakes.dir().display()))).map(|command| command.replace('\0', " ")).collect()
}

impl Buds {
    /// The page as soon as nothing more comes, and its rows
    fn page(&mut self) -> (View, Vec<Row>) {
        let view = self.menu.find("a page that is ready", |message| match message { ToShell::View(view) if !view.busy => Some(*view), _ => None });
        (view, self.rows())
    }
    fn rows(&mut self) -> Vec<Row> { self.menu.find("rows", |message| match message { ToShell::Set(rows) => Some(rows), _ => None }) }
    fn error(&mut self) -> String { self.menu.find("an error", |message| match message { ToShell::Error(error) => Some(error.text), _ => None }) }
    /// The errors up to the page that is ready, as each one takes the place of the one before
    fn errors(&mut self) -> Vec<String> {
        let mut errors = vec![];
        loop {
            match self.menu.find("a page that is ready", |message| match message { ToShell::Error(error) => Some(Some(error.text)), ToShell::View(view) if !view.busy => Some(None), _ => None }) {
                Some(error) => errors.push(error),
                None => return errors,
            }
        }
    }
    /// Picks a row and lets the window close, as the shell does it
    fn pick(mut self, id: &str) -> Fakes {
        self.menu.pick(id);
        self.menu.until("the menu closes", |message| matches!(message, ToShell::Close(_)));
        assert!(self.fakes.calls("connect").is_empty(), "nothing runs before the window is gone");
        self.menu.closed(Reason::Picked);
        self.menu.end();
        self.fakes
    }
}
fn ids(rows: &[Row]) -> Vec<&str> { rows.iter().map(|row| row.id.as_str()).collect() }
fn app_calls(fakes: &Fakes) -> Vec<String> { fakes.calls("app").into_iter().map(|call| call.args.join(" ")).filter(|call| call != "action --list" && call != "device --get-all --json").collect() }

#[test]
fn opens_at_once() {
    let mut buds = start(|fakes| fakes.answer("bluetoothctl", "devices", Answer { wait: 0.3, ..Default::default() }));
    let view = buds.menu.find("the first page", |message| match message { ToShell::View(view) => Some(*view), _ => None });
    assert_eq!((view.id.as_str(), view.placeholder.as_deref(), view.busy, view.search, view.accent), ("main", Some("Galaxy Buds…"), true, Search::Title, Accent::default()));
    assert!(view.other.is_none());
    buds.menu.end();
}

#[test]
fn connected_with_the_app() {
    let mut buds = start(|_| {});
    let (view, rows) = buds.page();
    assert_eq!((view.placeholder.as_deref(), view.status.as_deref(), view.columns, view.width), (Some("Test Buds…"), Some("AAC"), 0, Width::default()));
    let body = view.body.unwrap();
    assert_eq!((body.text.as_deref(), body.size), (Some("Left 80% · Right 75%"), Size::Large));
    // Both actions with the same title
    assert_eq!(ids(&rows), ["disconnect", "codec", "open", "action:AmbientToggle", "action:AncToggle", "action:LockTouchpadToggle", "battery"]);
    assert_eq!((rows[1].hint.as_deref(), rows[3].title.as_str()), (Some("AAC"), "Toggle ambient sound"));
    buds.menu.end();
}

#[test]
fn the_app_comes_later() {
    let mut buds = start(|fakes| {
        fakes.answer("app", "device --get-all --json", Answer { out: CHARGES.into(), wait: 1.5, ..Default::default() });
        fakes.answer("app", "action --list", "ShowBatteryPopup: Show the battery\n");
    });
    // Without its rows, but Disconnect works at once
    let charge = buds.menu.find("the charge that Bluetooth knows", |message| match message { ToShell::View(view) => view.body.and_then(|body| body.text), _ => None });
    assert_eq!(charge, "Battery 80%");
    let first = buds.rows();
    assert_eq!(ids(&first), ["disconnect", "codec", "open"]);
    // Nothing has moved
    assert_eq!(ids(&buds.page().1), ["disconnect", "codec", "open", "action:ShowBatteryPopup"]);
    buds.menu.end();
}

#[test]
fn connected_without_the_app() {
    let mut buds = start(|fakes| {
        no_app(fakes);
        fakes.answer("pw-metadata", "-n default 0 default.audio.sink", "update: value:'{\"name\":\"speakers\"}'\n");
    });
    let (view, rows) = buds.page();
    assert_eq!((view.status.as_deref(), view.body.unwrap().text.as_deref()), (Some("AAC"), Some("Battery 80%")));
    assert_eq!(ids(&rows), ["connect", "disconnect", "codec", "open", "tray"]);
    assert_eq!(rows[0].title, "Connect and switch audio");
    buds.menu.end();
    assert!(buds.fakes.calls("app").is_empty());
}

#[test]
fn not_connected() {
    let mut buds = start(|fakes| { away(fakes); no_app(fakes) });
    let (view, rows) = buds.page();
    assert_eq!((view.accent, view.icon, view.status.as_deref()), (Accent::Off, Icon::name("headphones-off"), Some("Disconnected")));
    assert_eq!(ids(&rows), ["connect", "open", "tray"]);
    assert_eq!((rows[0].title.as_str(), rows[2].hint.as_deref()), ("Connect", Some("GalaxyBudsClient")));
    buds.menu.end();
    assert!(buds.fakes.calls("pw-dump").is_empty());

    // The app runs, but does not know them either
    let mut buds = start(|fakes| { away(fakes); fakes.answer("app", "device --get-all --json", failing(0, "error: not connected")) });
    assert_eq!(ids(&buds.page().1), ["connect", "open"]);
    buds.menu.end();
    // Only the app has them
    let mut buds = start(away);
    let (view, rows) = buds.page();
    assert_eq!((view.accent, view.status.as_deref(), view.body.is_none()), (Accent::default(), Some("Disconnected"), true));
    assert_eq!(ids(&rows)[..2], ["connect", "open"]);
    buds.menu.end();
}

#[test]
fn what_failed_is_said() {
    let shows = |fails: &[(&str, &str, Answer)], errors: &[&str], status: &str, rows: &[&str]| {
        let mut buds = start(|fakes| for (program, args, answer) in fails { fakes.answer(program, args, answer.clone()) });
        assert_eq!(buds.errors().last().map(String::as_str), errors.last().copied());
        let last = buds.rows();
        assert_eq!(ids(&last), rows);
        // Still there after the other page, which has errors of its own
        if rows.contains(&"codec") && !errors.is_empty() {
            buds.menu.pick("codec");
            buds.page();
            buds.menu.back();
            assert_eq!(buds.error(), *errors.last().unwrap());
        }
        buds.menu.back();
        assert_eq!(buds.page().0.status.unwrap_or_default(), status);
        buds.menu.end();
    };
    let no_app = || ("busctl", "", failing(1, "no such name"));
    let all = ["disconnect", "codec", "open", "action:AmbientToggle", "action:AncToggle", "action:LockTouchpadToggle", "battery"];
    shows(&[], &[], "AAC", &all);
    // It writes that to its output and not to its errors
    shows(&[no_app(), ("bluetoothctl", "devices", Answer { out: "No default controller available\n".into(), code: 1, ..Default::default() })], &["Bluetooth is not available: No default controller available"], "Disconnected", &["connect", "open", "tray"]);
    shows(&[no_app(), ("bluetoothctl", &format!("info {BUDS}"), failing(1, "org.bluez.Error\n"))], &["Bluetooth is not available: org.bluez.Error"], "Disconnected", &["connect", "open", "tray"]);
    shows(&[no_app(), ("pw-dump", "", failing(1, "can't connect"))], &["Could not read the audio devices: can't connect"], "", &["connect", "disconnect", "open", "tray"]);
    shows(&[("pw-metadata", "", failing(1, "")), ("pw-metadata", "-n default 0 default.audio.sink", failing(1, ""))], &["Could not read the audio devices"], "AAC", &[&["connect"], &all[..]].concat());
    // It ends with 0 also if it failed
    shows(&[("app", "action --list", failing(0, "error: No reply from the service\n  at Tmds.DBus"))], &["GalaxyBudsClient did not list its actions: No reply from the service"], "AAC", &["disconnect", "codec", "open", "battery"]);
    // That the app has no buds is an answer, that it has none is not
    shows(&[("app", "device --get-all --json", failing(0, "error: not connected"))], &[], "AAC", &all.into_iter().filter(|id| *id != "battery").collect::<Vec<_>>());
    shows(&[("app", "device --get-all --json", failing(1, "error: no bus"))], &["GalaxyBudsClient did not say how the buds are: no bus"], "AAC", &all.into_iter().filter(|id| *id != "battery").collect::<Vec<_>>());
    // Both, as there is only room for one error
    shows(&[("pw-dump", "", failing(1, "")), ("app", "action --list", failing(0, "error: no"))], &["Could not read the audio devices · GalaxyBudsClient did not list its actions: no"], "", &["connect", "disconnect", "open", "battery"]);
}

#[test]
fn bluetooth_that_does_not_answer() {
    let mut buds = start(|fakes| { no_app(fakes); fakes.answer("bluetoothctl", "devices", Answer { wait: 20.0, ..Default::default() }) });
    assert_eq!(buds.errors(), ["Bluetooth did not answer in time"]);
    assert_eq!(ids(&buds.rows()), ["connect", "open", "tray"]);
    buds.menu.end();
}

#[test]
fn no_program_is_left_behind() {
    let mut buds = start(|fakes| { no_app(fakes); fakes.answer("bluetoothctl", "devices", Answer { wait: 60.0, ..Default::default() }) });
    buds.fakes.wait("bluetoothctl", 1);
    buds.menu.until("the first page", |message| matches!(message, ToShell::View(_)));
    buds.menu.closed(Reason::Cancelled);
    assert!(!running(&buds.fakes).is_empty());
    // Its limit ends with this program, so that has to wait
    buds.menu.end();
    assert_eq!(running(&buds.fakes), [""; 0]);
}

#[test]
fn the_codec_page() {
    let mut buds = start(|_| {});
    buds.page();
    buds.menu.pick("codec");
    let (view, rows) = buds.page();
    assert_eq!((view.id.as_str(), view.parent.as_deref(), view.placeholder.as_deref(), view.status.as_deref()), ("codec", Some("main"), Some("Audio Profile…"), Some("Test Buds")));
    assert_eq!(ids(&rows), ["a2dp-sink-sbc_xq", "a2dp-sink", "headset-head-unit"]);
    assert_eq!((rows[0].title.as_str(), rows[0].hint.as_deref(), rows[0].keywords.as_deref(), rows[0].icon.clone()), ("High Fidelity Playback", Some("A2DP Sink, codec SBC-XQ"), Some("A2DP Sink, codec SBC-XQ"), Icon::name("choice")));
    assert_eq!((rows[1].hint.as_deref(), rows[1].icon.clone(), &rows[1].state[..]), (Some("Active · A2DP Sink, codec AAC"), Icon::name("chosen"), &[State::Active][..]));

    buds.menu.back();
    assert_eq!(buds.page().0.id, "main");
    // Read again each time
    buds.fakes.answer("pw-dump", "", "[]");
    buds.menu.pick("codec");
    let (view, rows) = buds.page();
    assert_eq!((view.empty.as_deref(), rows.len()), (Some("No audio profiles right now"), 0));
    buds.menu.back();
    buds.page();
    buds.fakes.answer("pw-dump", "", failing(1, "no PipeWire"));
    buds.menu.pick("codec");
    assert_eq!(buds.error(), "Could not read the audio profiles: no PipeWire");
    buds.menu.end();
}

#[test]
fn choices_of_the_script() {
    for (id, args) in [("disconnect", vec!["disconnect"]), ("connect", vec!["connect"]), ("a2dp-sink", vec!["profile", "a2dp-sink"])] {
        let mut buds = start(|fakes| if id == "connect" { away(fakes) });
        buds.page();
        if id == "a2dp-sink" { buds.menu.pick("codec"); buds.page(); }
        // It has said this itself
        buds.fakes.answer("connect", "", failing(1, ""));
        let fakes = buds.pick(id);
        assert_eq!(fakes.calls("connect")[0].args, args);
        assert!(fakes.calls("notify").is_empty());
    }
}

#[test]
fn a_script_that_ends_without_a_word() {
    let mut buds = start(|_| {});
    buds.page();
    buds.menu.pick("codec");
    buds.page();
    buds.fakes.answer("connect", "", failing(3, "Object '99' not found\n"));
    let fakes = buds.pick("a2dp-sink");
    assert_eq!(fakes.wait("notify", 1)[0].args, ["-u", "normal", "-n", "nix-mascot-panicked", "-h", "string:synchronous:connect-galaxy-buds", "-t", "5000", "-e", "--", "Could not switch the codec of Test Buds", "Object '99' not found"]);
}

#[test]
fn actions_of_the_app() {
    // It ends with 0 also if it failed
    for (answer, body) in [(failing(0, ""), None), (failing(0, "error: Not supported\n"), Some("Not supported")), (failing(1, ""), Some("AncToggle"))] {
        let mut buds = start(|fakes| fakes.answer("app", "action --execute AncToggle", answer.clone()));
        buds.page();
        let fakes = buds.pick("action:AncToggle");
        assert_eq!(app_calls(&fakes), ["action --execute AncToggle"]);
        match body {
            None => assert!(fakes.calls("notify").is_empty()),
            Some(body) => assert_eq!(fakes.wait("notify", 1)[0].args[9..], ["--", "GalaxyBudsClient action failed", body]),
        }
    }
}

#[test]
fn battery_and_window() {
    let mut buds = start(|fakes| fakes.answer("app", "app", failing(0, "error: x")));
    buds.page();
    let fakes = buds.pick("battery");
    assert_eq!(app_calls(&fakes), ["app --show-battery-popup"]);
    assert!(fakes.calls("notify").is_empty());

    let mut buds = start(|_| {});
    buds.page();
    assert_eq!(app_calls(&buds.pick("open")), ["app --activate-window"]);
    // Also before it has said anything
    let mut buds = start(|fakes| fakes.answer("app", "device --get-all --json", Answer { out: CHARGES.into(), wait: 0.8, ..Default::default() }));
    buds.menu.until("the first rows", |message| matches!(message, ToShell::Set(rows) if !rows.is_empty()));
    assert_eq!(app_calls(&buds.pick("open")), ["app --activate-window"]);
    // Started if that failed, or if it does not run
    let mut buds = start(|fakes| fakes.answer("app", "app", failing(0, "error: x")));
    buds.page();
    let fakes = buds.pick("open");
    fakes.wait("app", 4);
    assert_eq!(app_calls(&fakes), ["app --activate-window", ""]);
    let mut buds = start(no_app);
    buds.page();
    let fakes = buds.pick("open");
    assert_eq!(fakes.wait("app", 1)[0].args, [""; 0]);
}

#[test]
fn the_tray() {
    let list = "list-unit-files galaxy-buds-client.service";
    let mut buds = start(|fakes| { no_app(fakes); fakes.answer("systemctl", &format!("--user {list}"), "UNIT FILE STATE\ngalaxy-buds-client.service enabled\n") });
    buds.page();
    let fakes = buds.pick("tray");
    assert_eq!(fakes.calls("systemctl")[1].args.join(" "), "--user start galaxy-buds-client.service");
    assert_eq!(fakes.wait("notify", 1)[0].args, ["-u", "low", "-n", "nix-mascot-with-headphones", "-h", "string:synchronous:connect-galaxy-buds", "-t", "3500", "-e", "--", "GalaxyBudsClient started", "Running minimized in the system tray"]);
    assert!(fakes.calls("app").is_empty());

    let mut buds = start(|fakes| { no_app(fakes); fakes.answer("systemctl", &format!("--user {list}"), failing(1, "")) });
    buds.page();
    let fakes = buds.pick("tray");
    assert_eq!(fakes.wait("app", 1)[0].args, ["/StartMinimized"]);
    fakes.wait("notify", 1);

    let mut buds = start(|fakes| {
        no_app(fakes);
        fakes.answer("systemctl", &format!("--user {list}"), "galaxy-buds-client.service enabled");
        fakes.answer("systemctl", "--user start", failing(1, "Job failed"));
    });
    buds.page();
    let fakes = buds.pick("tray");
    assert_eq!(fakes.wait("notify", 1)[0].args[9..], ["--", "Could not start GalaxyBudsClient", "Job failed"]);
}

#[test]
fn closing_does_nothing() {
    let mut buds = start(|_| {});
    buds.page();
    buds.menu.end();
    assert!(buds.fakes.calls("connect").is_empty() && app_calls(&buds.fakes).is_empty() && buds.fakes.calls("notify").is_empty());
}
