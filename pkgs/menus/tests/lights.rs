#![cfg(feature = "lights")]
use menus::{common::test::{Fakes, Menu, Request, Response, Server, fakes, server}, lights::*};
use serde_json::{Value, json};
use std::{fs, sync::{Arc, Mutex}, thread, time::{Duration, Instant}};
use wayland_shell_protocol::{Accent, Input, Layout, Reason, Row, State, ToShell, View};

/// A bridge that does what it is told and says how it is
#[derive(Clone)]
struct Bridge { home: Arc<Mutex<Value>>, /** What it refuses, by the end of the path */ broken: Arc<Mutex<Vec<&'static str>>>, slow: Arc<Mutex<Duration>> }
impl Bridge {
    fn start() -> (Self, Server) {
        let bridge = Self { home: Arc::new(Mutex::new(serde_json::from_str(include_str!("fixtures/lights/home.json")).unwrap())), broken: Arc::default(), slow: Arc::default() };
        let own = bridge.clone();
        (bridge, server(move |request| own.answer(request)))
    }
    fn answer(&self, request: &Request) -> Response {
        // Not while it is locked, several come at once
        let slow = *self.slow.lock().unwrap();
        thread::sleep(slow);
        if request.headers.get("hue-application-key").map(String::as_str) != Some("hidden-key") { return Response { status: 403, ..Default::default() } }
        let path = request.path.strip_prefix("/clip/v2/resource/").unwrap_or_default();
        let broken = self.broken.lock().unwrap().iter().any(|end| path == *end);
        let mut home = self.home.lock().unwrap();
        if request.method == "GET" {
            if broken { return Response { status: 500, ..Default::default() } }
            return json!({"errors": [], "data": home[path]}).to_string().as_str().into();
        }
        // With a good status, as the real one does it for a light without power
        if broken { return Response { status: 207, ..r#"{"data": [], "errors": [{"description": "device is unreachable"}]}"#.into() } }
        let (kind, id) = path.split_once('/').unwrap();
        let body: Value = serde_json::from_str(&request.body).unwrap();
        let one = home[kind].as_array_mut().unwrap().iter_mut().find(|one| one["id"] == id).unwrap();
        for key in ["on", "dimming"] { if !body[key].is_null() { one[key] = body[key].clone() } }
        // Another brightness is another scene
        if !body["dimming"].is_null() { for scene in home["scene"].as_array_mut().unwrap() { scene["status"]["active"] = "inactive".into() } }
        r#"{"data": [], "errors": []}"#.into()
    }
    fn breaks(&self, what: &[&'static str]) { *self.broken.lock().unwrap() = what.into() }
    fn delays(&self, ms: u64) { *self.slow.lock().unwrap() = Duration::from_millis(ms) }
}
/// What it was told to do
fn puts(server: &Server) -> Vec<String> {
    server.requests().iter().filter(|request| request.method == "PUT").map(|request| format!("{} {}", request.path.trim_start_matches("/clip/v2/resource/"), request.body)).collect()
}

fn start(fakes: &Fakes, address: &str) -> Menu {
    let file = fakes.dir().join("config.yaml");
    if !file.exists() { fs::write(&file, format!("Bridge: \"{address}\"\nkey: 'hidden-key'  \n")).unwrap() }
    Menu::start(run, fakes.settings::<Settings>(json!({"config": [fakes.dir().join("nothing.yaml"), file], "url": "http://{bridge}", "setup": [fakes.program("terminal"), "setup"]})))
}
fn address(server: &Server) -> String { server.url.trim_start_matches("http://").into() }
fn error(menu: &mut Menu) -> String { menu.find("an error", |message| match message { ToShell::Error(error) => Some(error.text), _ => None }) }
fn close(menu: &mut Menu) { menu.until("the menu closes", |message| matches!(message, ToShell::Close(_))); }

/// The next page and its rows, in the order in which they come
fn page(menu: &mut Menu) -> (View, Vec<Row>) {
    let (mut view, mut rows) = (None, None);
    while view.is_none() || rows.is_none() {
        match menu.next(Duration::from_secs(5)).unwrap_or_else(|| panic!("no page: {:#?}", menu.log())) {
            ToShell::View(new) => view = Some(*new),
            ToShell::Set(new) => rows = Some(new),
            _ => {}
        }
    }
    (view.unwrap(), rows.unwrap())
}
/// The rooms when they are there
fn home(menu: &mut Menu) -> (View, Vec<Row>) { loop { let page = page(menu); if !page.0.busy { return page } } }
fn room(menu: &mut Menu, id: &str) -> (View, Vec<Row>) {
    home(menu);
    menu.pick(&format!("room:{id}"));
    page(menu)
}
fn rows(menu: &mut Menu) -> Vec<Row> { menu.find("rows", |message| match message { ToShell::Set(rows) => Some(rows), _ => None }) }
fn ids(rows: &[Row]) -> Vec<&str> { rows.iter().map(|row| row.id.as_str()).collect() }
fn hint<'a>(rows: &'a [Row], id: &str) -> &'a str { rows.iter().find(|row| row.id == id).unwrap_or_else(|| panic!("no {id}")).hint.as_deref().unwrap_or("") }
fn named(row: &Row) -> &str { row.icon.as_ref().unwrap().name.as_deref().unwrap() }

#[test]
fn the_rooms() {
    let (fakes, (bridge, server)) = (fakes(), Bridge::start());
    bridge.delays(1000);
    let begin = Instant::now();
    let mut menu = start(&fakes, &address(&server));
    let (first, none) = page(&mut menu);
    assert!(first.busy && none.is_empty() && begin.elapsed() < Duration::from_millis(900));
    let (view, rows) = home(&mut menu);
    // All at the same time
    assert!(begin.elapsed() < Duration::from_secs(4));
    assert_eq!((view.placeholder.as_deref(), view.status.as_deref(), view.layout, view.columns), (Some("Select a Room…"), Some("2 of 4 on"), Layout::Tiles, 3));
    let shown: Vec<_> = rows.iter().map(|row| (row.title.as_str(), row.value.as_deref().unwrap(), row.subtitle.as_deref().unwrap_or(""), named(row), row.state.as_slice())).collect();
    assert_eq!(shown, [
        // The scene is still marked by the bridge, but the room is off
        ("Bedroom", "Off", "", "light-off", &[][..]), ("Kitchen", "100%", "Natural light", "light-on", &[State::Active]), ("living room", "45%", "Relax", "light-on", &[State::Active]),
        ("Unnamed Room", "Off", "", "light-off", &[]), ("Every room", "All off", "", "light-off", &[State::Quiet]),
    ]);
    assert_eq!((rows[2].keywords.as_deref(), rows[4].keywords.as_deref()), (Some("Relax"), Some("all lights off")));
    assert_eq!((view.input, view.other), (Input::Query, None));
    menu.end();
    assert!(puts(&server).is_empty());
    assert_eq!(server.requests().len(), 5);
}

#[test]
fn a_room() {
    let (fakes, (_, server)) = (fakes(), Bridge::start());
    let mut menu = start(&fakes, &address(&server));
    let (view, rows) = room(&mut menu, "r-living");
    assert_eq!((view.placeholder.as_deref(), view.status.as_deref(), view.parent.as_deref()), (Some("Action or Brightness %…"), Some("living room · 45%"), Some("main")));
    assert_eq!((view.select.as_deref(), view.query.as_deref(), view.input), (Some("off"), Some(""), Input::Query));
    let shown: Vec<_> = rows.iter().map(|row| (row.title.as_str(), row.hint.as_deref().unwrap_or(""), named(row), row.state.as_slice(), row.section.as_deref().unwrap_or(""))).collect();
    assert_eq!(shown, [
        ("Turn lights off", "", "light-off", &[State::Quiet][..], ""), ("Brightness +10%", "45% → 55%", "brighter", &[State::Quiet], ""), ("Brightness −10%", "45% → 35%", "darker", &[State::Quiet], ""),
        ("read 10", "", "scene", &[], "Scenes"), ("Relax", "Active", "scene", &[State::Active], "Scenes"),
        ("ceiling", "30%", "light-on", &[State::Active], "Lights"), ("Plug", "On", "light-on", &[State::Active], "Lights"), ("Shelf", "60%", "light-on", &[State::Active], "Lights"),
    ]);
    menu.back();
    let (view, _) = page(&mut menu);
    assert_eq!((view.id.as_str(), view.select.as_deref()), ("main", Some("room:r-living")));
    menu.pick("room:r-kitchen");
    let (_, rows) = page(&mut menu);
    assert_eq!((hint(&rows, "up"), hint(&rows, "smart:a-day"), hint(&rows, "scene:s-bright")), ("100% max", "All-day · Active", ""));
    menu.back();
    page(&mut menu);
    menu.pick("room:r-bed");
    let (view, rows) = page(&mut menu);
    assert_eq!(view.status.as_deref(), Some("Bedroom · Off"));
    assert_eq!((rows[0].title.as_str(), hint(&rows, "on"), hint(&rows, "up"), hint(&rows, "down")), ("Turn lights on", "All-day scene", "Off → 10%", "Off → 1%"));
    assert_eq!((hint(&rows, "smart:a-bed"), hint(&rows, "scene:s-night"), hint(&rows, "light:l-bed")), ("All-day", "", "Off"));
    menu.end();
    assert!(puts(&server).is_empty());
}

#[test]
fn choices_that_close() {
    for (id, choice, query, expected) in [
        ("r-living", "off", "", vec![r#"grouped_light/g-living {"on":{"on":false}}"#]),
        ("r-living", "level", " 00 % ", vec![r#"grouped_light/g-living {"on":{"on":false}}"#]),
        ("r-bed", "on", "", vec![r#"smart_scene/a-bed {"recall":{"action":"activate"}}"#]),
        ("r-kitchen", "smart:a-day", "", vec![r#"smart_scene/a-day {"recall":{"action":"activate"}}"#]),
        ("r-living", "scene:s-read", "", vec![r#"scene/s-read {"recall":{"action":"active"}}"#]),
    ] {
        let (fakes, (_, server)) = (fakes(), Bridge::start());
        let mut menu = start(&fakes, &address(&server));
        room(&mut menu, id);
        menu.act(choice, "", query);
        assert!(page(&mut menu).0.busy);
        close(&mut menu);
        menu.end();
        assert_eq!(puts(&server), expected);
        assert!(fakes.calls("notify").is_empty());
    }
}

#[test]
fn on_without_a_scene_for_the_day() {
    let (fakes, (bridge, server)) = (fakes(), Bridge::start());
    // It does not take the scene
    bridge.breaks(&["smart_scene/a-bed"]);
    let mut menu = start(&fakes, &address(&server));
    room(&mut menu, "r-bed");
    menu.pick("on");
    close(&mut menu);
    menu.end();
    assert_eq!(puts(&server), [r#"smart_scene/a-bed {"recall":{"action":"activate"}}"#, r#"grouped_light/g-bed {"on":{"on":true}}"#]);
}

#[test]
fn brightness_is_shown_at_once_and_only_the_last_one_is_sent() {
    let (fakes, (bridge, server)) = (fakes(), Bridge::start());
    let mut menu = start(&fakes, &address(&server));
    room(&mut menu, "r-living");
    bridge.delays(500);
    let begin = Instant::now();
    for expected in ["55% → 65%", "65% → 75%", "75% → 85%", "85% → 95%"] {
        menu.pick("up");
        let (view, rows) = page(&mut menu);
        assert_eq!(hint(&rows, "up"), expected);
        // The same row stays selected
        assert_eq!((view.select, view.query, view.busy), (None, None, false));
    }
    assert!(begin.elapsed() < Duration::from_millis(450));
    menu.until("what the bridge says afterwards", |message| matches!(message, ToShell::Set(rows) if hint(rows, "scene:s-relax").is_empty()));
    assert_eq!(puts(&server), [r#"grouped_light/g-living {"dimming":{"brightness":55},"on":{"on":true}}"#, r#"grouped_light/g-living {"dimming":{"brightness":85},"on":{"on":true}}"#]);
    menu.until("the brightness", |message| matches!(message, ToShell::View(view) if view.status.as_deref() == Some("living room · 85%")));
    menu.end();
}

#[test]
fn typed_numbers() {
    let (fakes, (_, server)) = (fakes(), Bridge::start());
    let mut menu = start(&fakes, &address(&server));
    room(&mut menu, "r-living");
    // What Enter will do comes first, although `10` is also in the names of other rows
    menu.query("10");
    let found = rows(&mut menu);
    assert_eq!((found[0].title.as_str(), ids(&found)), ("Set brightness to 10%", vec!["level", "up", "down", "scene:s-read"]));
    menu.query(" 250");
    assert_eq!(rows(&mut menu)[0].title, "Set brightness to 100%");
    menu.query("0%");
    assert_eq!(rows(&mut menu)[0].title, "Turn lights off");
    for (typed, level) in [("10", 10), ("007", 7), (" 45 % ", 45), ("250", 100), ("2,5", 3), ("0.2", 1), ("99999999999999999999999", 100)] {
        // Before the row for it is there
        menu.act("off", "", typed);
        let (view, rows) = page(&mut menu);
        assert_eq!((view.status, view.query.as_deref(), view.select), (Some(format!("living room · {level}%")), Some(""), None));
        assert_eq!((hint(&rows, "light:l-shelf"), hint(&rows, "light:l-plug")), (format!("{level}%").as_str(), "On"));
    }
    // It is not a number in a row that was chosen
    menu.act("scene:s-read", "", "10");
    close(&mut menu);
    menu.end();
    assert_eq!(puts(&server).last().unwrap(), r#"scene/s-read {"recall":{"action":"active"}}"#);
}

#[test]
fn a_sign_is_more_or_less() {
    for (typed, id, level) in [("+10", "up", 55), ("+10%", "up", 55), (" -10 ", "down", 35), ("-10%", "down", 35), ("−10", "down", 35)] {
        let (fakes, (_, server)) = (fakes(), Bridge::start());
        let mut menu = start(&fakes, &address(&server));
        room(&mut menu, "r-living");
        menu.query(typed);
        assert_eq!(ids(&rows(&mut menu)), [id]);
        menu.act(id, "", typed);
        let (view, rows) = page(&mut menu);
        assert_eq!((view.status, view.query.as_deref(), view.select.as_deref(), rows.len()), (Some(format!("living room · {level}%")), Some(""), Some(id), 8));
        menu.end();
        assert_eq!(puts(&server), [format!(r#"grouped_light/g-living {{"dimming":{{"brightness":{level}}},"on":{{"on":true}}}}"#)]);
    }
}

#[test]
fn only_whole_words_are_found() {
    let (fakes, (_, server)) = (fakes(), Bridge::start());
    let mut menu = start(&fakes, &address(&server));
    room(&mut menu, "r-bed");
    // `Turn lights on` has all of these letters in this order
    menu.query("NIGHT");
    assert_eq!(ids(&rows(&mut menu)), ["scene:s-night"]);
    for none in ["nosuch", "tlo", "-3", "1e1", "+5", "night zebra"] {
        menu.query(none);
        assert!(rows(&mut menu).is_empty(), "{none}");
        // Enter with a row of before
        menu.act("on", "", none);
    }
    // Nothing says that Enter would do something
    menu.back();
    let (view, _) = page(&mut menu);
    assert_eq!((view.id.as_str(), view.empty.as_deref()), ("main", Some("No room with this name")));
    menu.pick("room:r-bed");
    let (view, all) = page(&mut menu);
    assert_eq!((view.other, view.empty.as_deref()), (None, Some("No scene or light with this name")));
    // The same for Enter before the rows for the last key: neither the light nor the first row of all
    assert_eq!(all[0].id, "on");
    menu.act("on", "", "night");
    close(&mut menu);
    menu.end();
    assert_eq!(puts(&server), [r#"scene/s-night {"recall":{"action":"active"}}"#]);
}

#[test]
fn rooms_are_found_and_the_text_is_there_again() {
    let (fakes, (bridge, server)) = (fakes(), Bridge::start());
    bridge.delays(200);
    let mut menu = start(&fakes, &address(&server));
    // Typed before the rooms are there. Nothing may empty the field
    assert_eq!(page(&mut menu).0.query, None);
    menu.query("relax room");
    let (view, found) = home(&mut menu);
    assert_eq!((view.query, ids(&found)), (None, vec!["room:r-living"]));
    menu.query("lights OFF");
    assert_eq!(ids(&rows(&mut menu)), ["every"]);
    // `Unnamed Room` and `Every room` have the letters of it
    menu.query("rom");
    assert!(rows(&mut menu).is_empty());
    menu.query("room e");
    assert_eq!(ids(&rows(&mut menu)), ["room:r-bed", "room:r-living", "room:r-hall", "every"]);
    menu.act("room:r-hall", "", "room e");
    let (view, found) = page(&mut menu);
    assert_eq!((view.query.as_deref(), found.len()), (Some(""), 3));
    // The shell brings back the text of the page without a word
    menu.back();
    let (view, found) = page(&mut menu);
    assert_eq!((view.query.as_deref(), view.select.as_deref()), (Some("room e"), Some("room:r-hall")));
    assert_eq!(ids(&found), ["room:r-bed", "room:r-living", "room:r-hall", "every"]);
    // A second Enter for the page of before must not switch anything
    menu.pick("room:r-living");
    menu.pick("room:r-living");
    page(&mut menu);
    assert_eq!(menu.next(Duration::from_millis(50)), None);
    menu.end();
    assert!(puts(&server).is_empty());
}

#[test]
fn a_search_stays_while_the_bridge_answers() {
    let (fakes, (bridge, server)) = (fakes(), Bridge::start());
    let mut menu = start(&fakes, &address(&server));
    room(&mut menu, "r-living");
    menu.pick("light:l-plug");
    page(&mut menu);
    menu.query("shelf");
    assert_eq!(ids(&rows(&mut menu)), ["light:l-shelf"]);
    // The answer for the change, and what is read again after it
    bridge.home.lock().unwrap()["light"].as_array_mut().unwrap().iter_mut().find(|light| light["id"] == "l-shelf").unwrap()["dimming"]["brightness"] = 77.into();
    menu.until("what was read again", |message| matches!(message, ToShell::Set(rows) if { assert_eq!(ids(rows), ["light:l-shelf"]); hint(rows, "light:l-shelf") == "77%" }));
    menu.end();
}

#[test]
fn long_names_do_not_make_the_window_wider() {
    let (fakes, (bridge, server)) = (fakes(), Bridge::start());
    let name = "A room with a name that nobody would ever say as a whole";
    bridge.home.lock().unwrap()["room"].as_array_mut().unwrap().iter_mut().for_each(|room| room["metadata"]["name"] = name.into());
    bridge.breaks(&["grouped_light/g-living", "grouped_light/g-kitchen"]);
    let mut menu = start(&fakes, &address(&server));
    let (view, rows) = room(&mut menu, "r-living");
    // The brightness is still there
    assert_eq!((view.status.as_deref(), rows.len()), (Some("A room with a name that n… · 45%"), 8));
    menu.back();
    page(&mut menu);
    menu.pick("every");
    let said = error(&mut menu);
    assert!(said.starts_with("Failed to turn off A room") && said.ends_with('…') && said.chars().count() == 80, "{said}");
    // A notification has room for all of it
    bridge.delays(300);
    menu.until("one more try is possible", |message| matches!(message, ToShell::Set(rows) if rows.last().unwrap().state == [State::Quiet]));
    menu.pick("every");
    menu.closed(Reason::Cancelled);
    menu.end();
    assert_eq!(fakes.wait("notify", 1)[0].args.last().unwrap(), &format!("Failed to turn off {name}, {name}"));
}

#[test]
fn single_lights() {
    let (fakes, (bridge, server)) = (fakes(), Bridge::start());
    let mut menu = start(&fakes, &address(&server));
    room(&mut menu, "r-living");
    bridge.delays(300);
    // Found by typing: the row stays selected, the text goes
    menu.act("light:l-shelf", "", "she");
    let (view, rows) = page(&mut menu);
    assert_eq!((view.select.as_deref(), view.query.as_deref(), hint(&rows, "light:l-shelf")), (Some("light:l-shelf"), Some(""), "Off"));
    // None of them is lost, although the first is still being sent
    menu.pick("light:l-ceiling");
    assert_eq!(page(&mut menu).0.status.as_deref(), Some("living room · 45%"));
    menu.pick("light:l-plug");
    let (view, rows) = page(&mut menu);
    assert_eq!((view.status.as_deref(), rows[0].title.as_str()), (Some("living room · Off"), "Turn lights on"));
    menu.pick("light:l-plug");
    assert_eq!(page(&mut menu).0.status.as_deref(), Some("living room · 45%"));
    // Also not if the window closes now
    menu.closed(Reason::Cancelled);
    menu.end();
    assert_eq!(puts(&server), [r#"light/l-shelf {"on":{"on":false}}"#, r#"light/l-ceiling {"on":{"on":false}}"#, r#"light/l-plug {"on":{"on":true}}"#]);
}

#[test]
fn what_the_bridge_refuses_is_taken_back() {
    let (fakes, (bridge, server)) = (fakes(), Bridge::start());
    bridge.breaks(&["grouped_light/g-living", "light/l-shelf", "scene/s-read", "smart_scene/a-day"]);
    let mut menu = start(&fakes, &address(&server));
    room(&mut menu, "r-living");
    for (id, query, expected) in [
        ("up", "", "Failed to adjust brightness"), ("level", "80", "Failed to set brightness to 80%"), ("light:l-shelf", "", "Failed to switch the light"),
        ("scene:s-read", "", "Failed to activate scene"), ("off", "", "Failed to turn room off"),
    ] {
        menu.act(id, "", query);
        let mut last = vec![];
        let said = menu.find("an error", |message| match message { ToShell::Set(rows) => { assert!(!rows.is_empty()); None } ToShell::Error(error) => Some(error.text), _ => None });
        assert_eq!(said, expected);
        for line in menu.log() { if let ToShell::Set(rows) = serde_json::from_str(line).unwrap() { last = rows } }
        assert_eq!((hint(&last, "up"), hint(&last, "light:l-shelf")), ("45% → 55%", "60%"));
    }
    menu.back();
    menu.until("the rooms", |message| matches!(message, ToShell::Set(rows) if rows[0].id == "room:r-bed"));
    // A room without lights
    menu.pick("room:r-hall");
    page(&mut menu);
    menu.pick("on");
    assert_eq!(error(&mut menu), "Failed to turn room on");
    assert!(fakes.calls("notify").is_empty());
    // With the window gone it is a notification. The bridge must not be faster than the window
    bridge.delays(500);
    menu.pick("on");
    menu.closed(Reason::Cancelled);
    menu.end();
    let expected = ["-u", "normal", "-n", "nix-mascot-with-lantern", "-h", "string:synchronous:manage-lights", "-t", "4000", "-e", "--", "Manage Lights", "Failed to turn room on"];
    assert_eq!(fakes.wait("notify", 1)[0].args, expected);
}

#[test]
fn every_room_off() {
    let (fakes, (bridge, server)) = (fakes(), Bridge::start());
    let mut menu = start(&fakes, &address(&server));
    home(&mut menu);
    bridge.delays(1000);
    bridge.breaks(&["grouped_light/g-living"]);
    let begin = Instant::now();
    menu.pick("every");
    menu.until("that it works on it", |message| matches!(message, ToShell::Set(rows) if rows.last().unwrap().state == [State::Quiet, State::Busy]));
    assert_eq!(error(&mut menu), "Failed to turn off living room");
    // At the same time
    assert!(begin.elapsed() < Duration::from_millis(1900));
    assert_eq!(puts(&server).len(), 2);
    // Then what the bridge says
    menu.until("one room is on", |message| matches!(message, ToShell::View(view) if view.status.as_deref() == Some("1 of 4 on")));
    bridge.breaks(&[]);
    menu.pick("every");
    close(&mut menu);
    menu.end();
    assert_eq!(puts(&server)[2..], [r#"grouped_light/g-living {"on":{"on":false}}"#]);

    let mut menu = start(&fakes, &address(&server));
    let (view, rows) = home(&mut menu);
    assert_eq!(view.status.as_deref(), Some("All off"));
    assert!(rows.iter().all(|row| row.id != "every"));
    menu.end();
}

#[test]
fn no_rooms_and_missing_parts() {
    let (fakes, (bridge, server)) = (fakes(), Bridge::start());
    bridge.breaks(&["light", "smart_scene"]);
    let mut menu = start(&fakes, &address(&server));
    let (_, rows) = room(&mut menu, "r-kitchen");
    assert_eq!(rows.iter().map(|row| row.id.as_str()).collect::<Vec<_>>(), ["off", "up", "down", "scene:s-bright"]);
    menu.end();
    bridge.home.lock().unwrap()["room"] = json!([]);
    let mut menu = start(&fakes, &address(&server));
    let (view, rows) = home(&mut menu);
    assert_eq!((view.status.as_deref(), view.empty.as_deref(), rows.len()), (Some("No rooms"), Some("No Hue rooms found"), 0));
    menu.end();
}

#[test]
fn no_bridge_yet() {
    let fakes = fakes();
    // An empty file is as good as none
    fs::write(fakes.dir().join("config.yaml"), "bridge:\nkey:\n").unwrap();
    let mut menu = start(&fakes, "");
    let (view, rows) = home(&mut menu);
    assert_eq!((view.placeholder.as_deref(), view.accent, view.icon.unwrap().name.as_deref()), (Some("No Hue Bridge Yet"), Accent::Off, Some("link-off")));
    assert_eq!(rows.iter().map(|row| row.title.as_str()).collect::<Vec<_>>(), ["Pair Philips Hue Bridge"]);
    menu.pick("setup");
    close(&mut menu);
    menu.end();
    assert_eq!(fakes.wait("terminal", 1)[0].args, ["setup"]);
    assert!(fakes.calls("notify").is_empty());
}

#[test]
fn a_bridge_out_of_reach() {
    let (fakes, (bridge, server)) = (fakes(), Bridge::start());
    // Nobody listens there
    let mut menu = start(&fakes, "127.0.0.1:1");
    let (view, rows) = home(&mut menu);
    assert_eq!((view.placeholder.as_deref(), view.accent, view.parent), (Some("Hue Bridge Unreachable"), Accent::Off, None));
    assert_eq!(rows.iter().map(|row| row.title.as_str()).collect::<Vec<_>>(), ["Try again", "Set up the bridge"]);
    assert_eq!(error(&mut menu), "Could not reach Hue Bridge at 127.0.0.1:1");
    menu.pick("retry");
    let (view, rows) = page(&mut menu);
    assert!(view.busy && rows[0].state == [State::Busy]);
    assert_eq!(error(&mut menu), "Still unable to reach Hue Bridge at 127.0.0.1:1");
    // Another address, but not our key
    let write = |key: &str| fs::write(fakes.dir().join("config.yaml"), format!("bridge: {}\nkey: {key}\n", address(&server))).unwrap();
    write("wrong");
    menu.pick("retry");
    assert_eq!(error(&mut menu), format!("Hue Bridge at {} does not accept the key", address(&server)));
    write("hidden-key");
    bridge.breaks(&["room"]);
    menu.pick("retry");
    assert!(error(&mut menu).starts_with("Still unable to reach"));
    bridge.breaks(&[]);
    menu.pick("retry");
    menu.until("the rooms", |message| matches!(message, ToShell::View(view) if view.id == "main" && view.accent == Accent::Primary));
    assert!(!menu.log().concat().contains("hidden-key"));
    menu.end();
    assert!(fakes.calls("notify").is_empty() && fakes.calls("terminal").is_empty());
}
