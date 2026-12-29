//! Rooms, scenes and lights of a Hue bridge, over its own interface (CLIP v2). The configuration of `openhue`
//! has its address and our key.
//!
//! This menu searches its rows itself, by whole words. The shell also takes a row that only has the letters somewhere,
//! and `night` must not select `Turn lights off`
use crate::common::{http, notify, prelude::*, run};
use serde_json::{Value, json};
use std::{collections::HashMap, fs, path::PathBuf, sync::{Arc, atomic::{AtomicU64, Ordering}}, thread};

#[derive(Deserialize)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
    /// Where `openhue` keeps address and key. The first file that is there counts
    pub config: Vec<PathBuf>,
    /// `{bridge}` is the address. Another one is only for tests
    #[serde(default = "secure")]
    pub url: String,
    /// Opens a window that connects a bridge
    pub setup: Vec<String>,
}
fn secure() -> String { "https://{bridge}".into() }

const READ: u64 = 1;
const SENT: u64 = 2;
/// The bridge needs a moment until a change is in everything it says
const SETTLE: Duration = Duration::from_millis(800);

#[derive(Clone, Debug, PartialEq)]
struct Light { id: String, name: String, on: bool, /** `None` if it cannot be dimmed */ level: Option<u8> }
#[derive(Clone, Debug, PartialEq)]
struct Scene { id: String, name: String, active: bool }
#[derive(Clone, Debug, PartialEq)]
struct Room { id: String, name: String, /** The service for all of its lights */ group: Option<String>, on: bool, level: u8, lights: Vec<Light>, smart: Vec<Scene>, scenes: Vec<Scene> }

fn percent(value: &Value) -> Option<u8> { value.as_f64().map(|level| level.round().clamp(0.0, 100.0) as u8) }
fn text(value: &Value) -> String { value.as_str().unwrap_or_default().into() }
fn name(of: &Value, missing: &str) -> String { of["metadata"]["name"].as_str().filter(|name| !name.is_empty()).unwrap_or(missing).into() }
fn by_name<T>(mut all: Vec<T>, name: impl Fn(&T) -> &String) -> Vec<T> { all.sort_by_key(|one| name(one).to_lowercase()); all }

/// Each is the `data` of what the bridge says about a kind of thing
fn rooms(rooms: &[Value], groups: &[Value], lights: &[Value], scenes: &[Value], smart: &[Value]) -> Vec<Room> {
    let all = rooms.iter().filter(|room| room["id"].is_string()).map(|room| {
        let (id, list) = (&room["id"], |key: &str| room[key].as_array().map(Vec::as_slice).unwrap_or_default());
        let group = list("services").iter().find(|service| service["rtype"] == "grouped_light").and_then(|service| groups.iter().find(|group| group["id"] == service["rid"]));
        // A room has devices, and a device has lights
        let inside = |light: &&Value| list("children").iter().any(|child| child["rid"] == light["owner"]["rid"] || child["rid"] == light["id"]);
        let of_room = |all: &[Value], missing: &str, active: fn(&Value) -> bool| {
            let scenes = all.iter().filter(|scene| scene["group"]["rid"] == *id).map(|scene| Scene { id: text(&scene["id"]), name: name(scene, missing), active: active(scene) });
            by_name(scenes.collect(), |scene| &scene.name)
        };
        Room {
            id: text(id), name: name(room, "Unnamed Room"), group: group.map(|group| text(&group["id"])),
            on: group.is_some_and(|group| group["on"]["on"] == true), level: group.and_then(|group| percent(&group["dimming"]["brightness"])).unwrap_or(0),
            lights: by_name(lights.iter().filter(inside).map(|light| Light {
                id: text(&light["id"]), name: name(light, "Light"), on: light["on"]["on"] == true, level: percent(&light["dimming"]["brightness"]),
            }).collect(), |light| &light.name),
            smart: of_room(smart, "All-day scene", |scene| scene["state"].as_str().or(scene["state"]["status"].as_str()) == Some("active")),
            scenes: of_room(scenes, "Unnamed Scene", |scene| scene["status"]["active"].as_str().is_some_and(|active| !active.is_empty() && active != "inactive")),
        }
    });
    by_name(all.collect(), |room| &room.name)
}

impl Room {
    fn value(&self) -> String { if self.on { format!("{}%", self.level) } else { "Off".into() } }
    fn scene(&self) -> Option<&Scene> { self.smart.iter().chain(&self.scenes).find(|scene| scene.active && self.on) }

    fn card(&self) -> Row {
        let scene = self.scene().map(|scene| scene.name.clone());
        Row {
            value: Some(self.value()), subtitle: scene.clone(), keywords: scene, icon: Icon::name(if self.on { "light-on" } else { "light-off" }),
            state: if self.on { vec![State::Active] } else { vec![] }, ..Row::new(format!("room:{}", self.id), &self.name)
        }
    }

    fn rows(&self) -> Vec<Row> {
        let quiet = |id: &str, icon: &str, title: &str, hint: Option<String>| Row { icon: Icon::name(icon), hint, state: vec![State::Quiet], ..Row::new(id, title) };
        let mut rows = vec![if self.on { quiet("off", "light-off", "Turn lights off", None) } else { quiet("on", "light-on", "Turn lights on", self.smart.first().map(|scene| scene.name.clone())) }];
        for (id, icon, title, up) in [("up", "brighter", "Brightness +10%", true), ("down", "darker", "Brightness −10%", false)] {
            let hint = match (self.on, up, self.level) {
                (true, true, 100) => "100% max".into(),
                (true, false, 0 | 1) => "1% min".into(),
                _ => format!("{} → {}%", self.value(), self.step(up)),
            };
            // Its title has a real minus sign, which nobody types
            rows.push(Row { keywords: (!up).then(|| "-10%".into()), ..quiet(id, icon, title, Some(hint)) });
        }
        let mut add = |id: String, icon: &str, title: &str, hint: Option<String>, active: bool, section: &str| {
            rows.push(Row { icon: Icon::name(icon), hint, section: Some(section.into()), state: if active { vec![State::Active] } else { vec![] }, ..Row::new(id, title) });
        };
        for scene in &self.smart {
            let active = scene.active && self.on;
            add(format!("smart:{}", scene.id), "all-day", &scene.name, Some(if active { "All-day · Active" } else { "All-day" }.into()), active, "Scenes");
        }
        for scene in &self.scenes {
            let active = scene.active && self.on;
            add(format!("scene:{}", scene.id), "scene", &scene.name, active.then(|| "Active".into()), active, "Scenes");
        }
        for light in &self.lights {
            let hint = match (light.on, light.level) { (false, _) => "Off".into(), (true, Some(level)) => format!("{level}%"), (true, None) => "On".into() };
            add(format!("light:{}", light.id), if light.on { "light-on" } else { "light-off" }, &light.name, Some(hint), light.on, "Lights");
        }
        rows
    }

    /// 10 % more or less. One that is off begins at the bottom
    fn step(&self, up: bool) -> u8 {
        match (self.on, up) { (true, true) => (self.level + 10).min(100), (true, false) => self.level.saturating_sub(10).max(1), (false, true) => 10, (false, false) => 1 }
    }
}

/// `45`, `45 %` or `2,5` as a brightness. With a sign it is one of the rows for 10 % more or less
fn typed(text: &str) -> Option<u8> {
    let text = text.trim();
    let digits = text.strip_suffix('%').unwrap_or(text).trim_end().replace(',', ".");
    // Not `1e3` or `inf`
    let number: f64 = digits.parse().ok().filter(|_| digits.starts_with(|c: char| c.is_ascii_digit()) && !digits.contains(|c: char| c.is_alphabetic()))?;
    // Only 0 is off
    Some(if number == 0.0 { 0 } else { number.round().clamp(1.0, 100.0) as u8 })
}
/// Says what Enter does with a number
fn level(level: u8) -> Row {
    let (icon, title) = if level == 0 { ("light-off", "Turn lights off".into()) } else { ("brighter", format!("Set brightness to {level}%")) };
    Row { icon: Icon::name(icon), ..Row::new("level", title) }
}

/// Every word is in the title or in the keywords
fn fits(row: &Row, text: &str) -> bool {
    let (title, more) = (row.title.to_lowercase(), row.keywords.as_deref().unwrap_or_default().to_lowercase());
    text.to_lowercase().split_whitespace().all(|word| title.contains(word) || more.contains(word))
}
fn cut(text: &str, most: usize) -> String {
    if text.chars().count() > most { text.chars().take(most - 1).chain(['…']).collect() } else { text.into() }
}

#[derive(Clone, Debug, PartialEq)]
enum Change { Off, On, Level(u8), /** By one of the rows for 10 % */ Step(u8), Light(String, bool), Smart(String), Scene(String), /** Every room off */ Every }
/// Something that the bridge has to do
#[derive(Clone, Debug)]
struct Order { room: String, change: Change }

impl Order {
    /// What it is about. A newer one takes the place of one that still waits
    fn target(&self) -> &str { if let Change::Light(id, _) = &self.change { id } else { &self.room } }
    /// The window closes when it is done
    fn last(&self) -> bool { !matches!(self.change, Change::Level(_) | Change::Step(_) | Change::Light(..)) }

    /// How it is afterwards
    fn apply(&self, rooms: &mut [Room]) {
        let Some(room) = rooms.iter_mut().find(|room| room.id == self.room) else { return };
        match &self.change {
            Change::Level(level) | Change::Step(level) => {
                (room.on, room.level) = (true, *level);
                for light in &mut room.lights { (light.on, light.level) = (true, light.level.map(|_| *level)) }
            }
            Change::Light(id, on) => {
                if let Some(light) = room.lights.iter_mut().find(|light| light.id == *id) { light.on = *on }
                room.on = room.lights.iter().any(|light| light.on);
            }
            // The window closes
            _ => {}
        }
    }

    /// An error is a text for the window
    fn send(&self, settings: &Settings, bridge: &Bridge, rooms: &[Room]) -> Result<(), String> {
        let room = rooms.iter().find(|room| room.id == self.room);
        let group = |body: Value| room.and_then(|room| room.group.as_ref()).is_some_and(|id| bridge.put(settings, &format!("grouped_light/{id}"), body));
        let off = || json!({"on": {"on": false}});
        let smart = |id: &str| bridge.put(settings, &format!("smart_scene/{id}"), json!({"recall": {"action": "activate"}}));
        let (worked, error) = match &self.change {
            Change::Off => (group(off()), "Failed to turn room off".into()),
            // As the scene for the whole day has it, if there is one
            Change::On => (room.and_then(|room| room.smart.first()).is_some_and(|scene| smart(&scene.id)) || group(json!({"on": {"on": true}})), "Failed to turn room on".into()),
            Change::Level(level) | Change::Step(level) => (
                group(json!({"on": {"on": true}, "dimming": {"brightness": level}})),
                if matches!(self.change, Change::Step(_)) { "Failed to adjust brightness".into() } else { format!("Failed to set brightness to {level}%") },
            ),
            Change::Light(id, on) => (bridge.put(settings, &format!("light/{id}"), json!({"on": {"on": on}})), "Failed to switch the light".into()),
            Change::Smart(id) => (smart(id), "Failed to activate all-day scene".into()),
            Change::Scene(id) => (bridge.put(settings, &format!("scene/{id}"), json!({"recall": {"action": "active"}})), "Failed to activate scene".into()),
            Change::Every => {
                let failed: Vec<&str> = thread::scope(|scope| {
                    let all: Vec<_> = rooms.iter().filter(|room| room.on).map(|room| {
                        let id = room.group.as_ref();
                        (room, scope.spawn(move || id.is_some_and(|id| bridge.put(settings, &format!("grouped_light/{id}"), off()))))
                    }).collect();
                    all.into_iter().filter_map(|(room, worked)| (!worked.join().unwrap_or(false)).then_some(room.name.as_str())).collect()
                });
                (failed.is_empty(), format!("Failed to turn off {}", failed.join(", ")))
            }
        };
        if worked { Ok(()) } else { Err(error) }
    }
}

#[derive(Clone)]
struct Bridge { address: String, key: String }

/// Two lines of YAML: `bridge: ADDRESS` and `key: KEY`
fn config(text: &str) -> Option<Bridge> {
    let value = |name: &str| text.lines().find_map(|line| {
        let (key, value) = line.split_once(':')?;
        Some(value.trim().trim_matches(['"', '\'']).trim().to_string()).filter(|value| key.trim().eq_ignore_ascii_case(name) && !value.is_empty())
    });
    Some(Bridge { address: value("bridge")?, key: value("key")? })
}

impl Bridge {
    fn request(&self, settings: &Settings, path: &str, body: Option<&str>) -> Result<http::Reply, RunError> {
        let url = format!("{}/clip/v2/resource/{path}", settings.url.replace("{bridge}", &self.address));
        let headers = [("hue-application-key", self.key.as_str()), ("Content-Type", "application/json")];
        // It has made its certificate itself
        let request = http::Request { url: &url, headers: &headers[..if body.is_some() { 2 } else { 1 }], body, limit: Duration::from_secs(4), insecure: true };
        if body.is_some() { http::put(&settings.common, request) } else { http::get(&settings.common, request) }
    }
    fn put(&self, settings: &Settings, path: &str, body: Value) -> bool {
        let Ok(reply) = self.request(settings, path, Some(&body.to_string())) else { return false };
        // It can also say in a good answer what did not work
        reply.ok() && reply.json::<Value>().ok().and_then(|answer| Some(answer["errors"].as_array()?.is_empty())).unwrap_or(true)
    }
    fn get(&self, settings: &Settings, kind: &str) -> Result<Vec<Value>, Problem> {
        let reply = self.request(settings, kind, None).ok().ok_or_else(|| Problem::Silent(self.address.clone()))?;
        if matches!(reply.status, 401 | 403) { return Err(Problem::Refused(self.address.clone())) }
        match reply.json::<Value>().ok().filter(|_| reply.ok()).map(|mut answer| answer["data"].take()) { Some(Value::Array(all)) => Ok(all), _ => Err(Problem::Silent(self.address.clone())) }
    }
}

#[derive(Clone, Debug, PartialEq)]
enum Problem { /** `openhue` was never set up */ NoBridge, Silent(String), Refused(String) }

struct Home { bridge: Bridge, rooms: Vec<Room>, /** Nothing is missing */ whole: bool }

fn read(settings: &Settings) -> Result<Home, Problem> {
    let file = settings.config.iter().find_map(|file| fs::read_to_string(file).ok());
    let bridge = file.as_deref().and_then(config).ok_or(Problem::NoBridge)?;
    let [all, groups, lights, scenes, smart] = thread::scope(|scope| {
        let bridge = &bridge;
        ["room", "grouped_light", "light", "scene", "smart_scene"].map(|kind| scope.spawn(move || bridge.get(settings, kind))).map(|kind| kind.join().unwrap_or(Err(Problem::NoBridge)))
    });
    let (all, groups) = (all?, groups?);
    // Rooms can be switched without these
    let whole = lights.is_ok() && scenes.is_ok() && smart.is_ok();
    let [lights, scenes, smart] = [lights, scenes, smart].map(Result::unwrap_or_default);
    Ok(Home { rooms: rooms(&all, &groups, &lights, &scenes, &smart), bridge, whole })
}

#[derive(Clone, Debug, PartialEq)]
enum Page { Rooms, Room(String), NoBridge, Silent }

struct Lights {
    shell: Shell,
    settings: Arc<Settings>,
    bridge: Option<Bridge>,
    page: Page,
    /// As the bridge has said it, or done it
    known: Vec<Room>,
    /// With what it still has to do, which is what the window shows
    shown: Vec<Room>,
    /// One at a time, in this order
    sending: Option<Order>,
    waiting: Vec<Order>,
    /// The bridge is asked for all of it, for the first time or again
    reading: bool,
    /// The page that the window shows
    drawn: String,
    /// What is in the field of each page, or was when it was left, as the shell brings that back
    texts: HashMap<String, String>,
    /// Counts orders, so that an answer from before the last one is not used
    turn: Arc<AtomicU64>,
}

type Read = (u64, Option<Result<Home, Problem>>);

impl Lights {
    fn read(&mut self) {
        self.reading = true;
        let (settings, turn) = (self.settings.clone(), self.turn.load(Ordering::Relaxed));
        job(&self.shell.events(), READ, move || -> Read { (turn, Some(read(&settings))) });
    }
    /// What a change does to scenes and the brightness of a room only the bridge knows
    fn read_again(&self) {
        let (settings, turns) = (self.settings.clone(), self.turn.clone());
        let turn = turns.load(Ordering::Relaxed);
        job(&self.shell.events(), READ, move || -> Read {
            thread::sleep(SETTLE);
            (turn, (turns.load(Ordering::Relaxed) == turn).then(|| read(&settings)))
        });
    }

    fn leaving(&self) -> bool { self.sending.iter().chain(&self.waiting).any(Order::last) }
    /// A new page has to be there before its rows. On the same one the rows come first, or it would say for a moment
    /// that there are none
    fn show(&mut self, mut view: View, rows: Vec<Row>) {
        if let Some(query) = &view.query { self.texts.insert(view.id.clone(), query.clone()); }
        let text = self.texts.get(&view.id).cloned().unwrap_or_default();
        let rows = self.matching(rows, &text);
        // Not on the first one, where something may be typed already
        if !self.drawn.is_empty() && self.drawn != view.id { view.query = Some(text) }
        if self.drawn == view.id {
            self.shell.set(rows);
            self.shell.view(view);
        } else {
            self.drawn.clone_from(&view.id);
            self.shell.view(view);
            self.shell.set(rows);
        }
    }
    /// The rows for a text, in their order. A number is a brightness first, also if it is in a title
    fn matching(&self, rows: Vec<Row>, text: &str) -> Vec<Row> {
        let number = typed(text).filter(|_| matches!(self.page, Page::Room(_))).map(level);
        number.into_iter().chain(rows.into_iter().filter(|row| fits(row, text))).collect()
    }
    /// One line, a longer one would make the window wider than the screen
    fn error(&self, text: &str) { self.shell.error(cut(text, 80)); }
    /// All rows of the page
    fn rows(&self) -> Vec<Row> {
        let retry = Row { icon: Icon::name("refresh"), state: if self.reading { vec![State::Busy] } else { vec![] }, ..Row::new("retry", "Try again") };
        let setup = |title| Row { icon: Icon::name("settings"), ..Row::new("setup", title) };
        match &self.page {
            Page::Rooms => {
                let mut rows: Vec<Row> = self.shown.iter().map(Room::card).collect();
                if self.shown.iter().any(|room| room.on) {
                    let busy = self.sending.as_ref().is_some_and(|order| order.change == Change::Every);
                    rows.push(Row {
                        value: Some("All off".into()), icon: Icon::name("light-off"), keywords: Some("all lights off".into()),
                        state: [State::Quiet].into_iter().chain(busy.then_some(State::Busy)).collect(), ..Row::new("every", "Every room")
                    });
                }
                rows
            }
            Page::Room(id) => self.shown.iter().find(|room| room.id == *id).map(Room::rows).unwrap_or_default(),
            Page::Silent => vec![retry, setup("Set up the bridge")],
            Page::NoBridge => vec![setup("Pair Philips Hue Bridge")],
        }
    }
    fn draw(&mut self) { self.draw_with(None, None) }
    /// The page that is shown, with another selection or text in the field
    fn draw_with(&mut self, select: Option<String>, query: Option<&str>) {
        let rows = self.rows();
        let view = View { icon: Icon::name("light-on"), input: Input::Query, sort: Sort::None, select, query: query.map(Into::into), busy: self.reading || self.leaving(), ..Default::default() };
        match &self.page {
            Page::Rooms => {
                let on = self.shown.iter().filter(|room| room.on).count();
                let status = match (self.shown.len(), on) { _ if self.reading => None, (0, _) => Some("No rooms".into()), (_, 0) => Some("All off".into()), (all, on) => Some(format!("{on} of {all} on")) };
                let view = View { id: "main".into(), layout: Layout::Tiles, columns: 3, placeholder: Some("Select a Room…".into()), status, empty: Some(if self.shown.is_empty() { "No Hue rooms found" } else { "No room with this name" }.into()), ..view };
                self.show(view, rows);
            }
            Page::Room(id) => {
                let Some(room) = self.shown.iter().find(|room| room.id == *id) else { return };
                let view = View {
                    // Beside a longer name there is no room for the text
                    id: format!("room:{id}"), parent: Some("main".into()), placeholder: Some("Action or Brightness %…".into()), status: Some(format!("{} · {}", cut(&room.name, 26), room.value())),
                    empty: Some("No scene or light with this name".into()), ..view
                };
                self.show(view, rows);
            }
            Page::NoBridge | Page::Silent => {
                let (id, columns, title) = if self.page == Page::Silent { ("silent", 2, "Hue Bridge Unreachable") } else { ("none", 1, "No Hue Bridge Yet") };
                self.show(View { id: id.into(), layout: Layout::Tiles, columns, accent: Accent::Off, icon: Icon::name("link-off"), placeholder: Some(title.into()), ..view }, rows);
            }
        }
    }

    /// Shows a change at once and sends it when it is its turn
    fn order(&mut self, room: &str, change: Change) {
        let order = Order { room: room.into(), change };
        self.turn.fetch_add(1, Ordering::Relaxed);
        order.apply(&mut self.shown);
        self.waiting.retain(|waiting| waiting.target() != order.target());
        self.waiting.push(order);
        self.next();
    }
    fn next(&mut self) {
        if self.sending.is_some() || self.waiting.is_empty() { return }
        let (order, Some(bridge)) = (self.waiting.remove(0), self.bridge.clone()) else { return };
        self.sending = Some(order.clone());
        let (settings, rooms) = (self.settings.clone(), self.known.clone());
        job(&self.shell.events(), SENT, move || order.send(&settings, &bridge, &rooms));
    }

    fn sent(&mut self, result: Result<(), String>) {
        let Some(order) = self.sending.take() else { return };
        if result.is_ok() { order.apply(&mut self.known) }
        // Without the one that failed
        self.shown = self.known.clone();
        for order in &self.waiting { order.apply(&mut self.shown) }
        self.next();
        let open = !self.shell.is_closed();
        if result.is_ok() && order.last() {
            self.shell.close();
            return;
        }
        if open { self.draw() }
        if let Err(error) = result {
            if open { self.error(&error) } else {
                notify::send(&self.settings.common, Notice { title: "Manage Lights", body: &error, icon: "nix-mascot-with-lantern", tag: "manage-lights", ms: 4000, transient: true, ..Default::default() });
            }
        }
        if open && self.sending.is_none() { self.read_again() }
    }

    fn found(&mut self, (turn, result): Read) {
        let first = std::mem::take(&mut self.reading);
        // Something was changed since
        if !first && (turn != self.turn.load(Ordering::Relaxed) || self.sending.is_some()) { return }
        match result {
            Some(Ok(home)) if first || home.whole => {
                (self.bridge, self.known, self.shown) = (Some(home.bridge), home.rooms.clone(), home.rooms);
                let there = match &self.page { Page::Room(id) => self.shown.iter().any(|room| room.id == *id), page => *page == Page::Rooms };
                if !there { self.page = Page::Rooms }
                self.draw();
            }
            Some(Err(problem)) if first => {
                let again = self.page == Page::Silent;
                self.page = if problem == Problem::NoBridge { Page::NoBridge } else { Page::Silent };
                self.draw();
                match problem {
                    Problem::NoBridge => {}
                    Problem::Refused(address) => self.error(&format!("Hue Bridge at {address} does not accept the key")),
                    Problem::Silent(address) => self.error(&format!("{} Hue Bridge at {address}", if again { "Still unable to reach" } else { "Could not reach" })),
                }
            }
            // Later it only is not newer
            _ => {}
        }
    }

    fn typed(&mut self, typed: Text) {
        // Nothing but the text has changed, so the page stays as it is
        if typed.view == self.drawn { self.shell.set(self.matching(self.rows(), &typed.text)); }
        self.texts.insert(typed.view, typed.text);
    }

    fn pick(&mut self, pick: Pick) {
        if self.reading || self.leaving() || pick.view != self.drawn { return }
        // Enter can come before the rows for the last key, and then the row is one for an older text
        let rows = self.matching(self.rows(), &pick.query);
        let Some(id) = rows.iter().find(|row| row.id == pick.id).or(rows.first()).map(|row| row.id.clone()) else { return };
        self.texts.insert(pick.view, pick.query.clone());
        let (kind, of) = id.split_once(':').unwrap_or((&id, ""));
        match (&self.page.clone(), kind) {
            (_, "setup") => {
                if run::detached(&self.settings.setup).is_err() { self.shell.error("Could not open a terminal"); return }
                self.shell.close();
            }
            (_, "retry") => {
                self.read();
                self.draw();
            }
            (Page::Rooms, "every") => {
                self.order("", Change::Every);
                self.draw();
            }
            (Page::Rooms, "room") => if let Some(room) = self.shown.iter().find(|room| room.id == of) {
                let first = room.rows()[0].id.clone();
                self.page = Page::Room(of.into());
                // Not where it was left the last time
                self.draw_with(Some(first), Some(""));
            }
            (Page::Room(room), kind) => {
                let Some(shown) = self.shown.iter().find(|shown| shown.id == *room) else { return };
                let change = match kind {
                    "level" => match typed(&pick.query) { Some(0) => Change::Off, Some(level) => Change::Level(level), None => return },
                    "off" => Change::Off,
                    "on" => Change::On,
                    "up" | "down" => Change::Step(shown.step(kind == "up")),
                    "light" => match shown.lights.iter().find(|light| light.id == of) { Some(light) => Change::Light(of.into(), !light.on), None => return },
                    "smart" => Change::Smart(of.into()),
                    "scene" => Change::Scene(of.into()),
                    _ => return,
                };
                let stays = matches!(change, Change::Step(_) | Change::Light(..));
                self.order(room, change);
                // The same row again and again, also if it was found by typing. After a number the first one
                let clear = !pick.query.is_empty() && !self.leaving();
                self.draw_with((clear && stays).then_some(id), clear.then_some(""));
            }
            _ => {}
        }
    }
}

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let mut lights = Lights {
        shell, settings: Arc::new(settings), bridge: None, page: Page::Rooms, known: vec![], shown: vec![], sending: None, waiting: vec![], reading: false, drawn: String::new(), texts: HashMap::new(), turn: Arc::default(),
    };
    lights.read();
    lights.draw();
    loop {
        // The last changes still have to arrive. That the window is gone is known before its last
        // Enter was read, so this looks at the queue afterwards
        let closed = lights.shell.is_closed();
        let event = match events.try_recv() {
            Ok(event) => event,
            Err(_) if closed && lights.sending.is_none() => return,
            Err(_) => match events.recv() { Ok(event) => event, Err(_) => return },
        };
        match event {
            Event::Done(READ, home) => lights.found(take(home)),
            Event::Done(SENT, result) => lights.sent(take(result)),
            Event::Shell(FromShell::Query(typed)) => lights.typed(typed),
            Event::Shell(FromShell::Pick(pick)) => lights.pick(pick),
            Event::Shell(FromShell::Back(_)) => if let Page::Room(id) = std::mem::replace(&mut lights.page, Page::Rooms) {
                lights.draw_with(Some(format!("room:{id}")), None);
            }
            _ => {}
        }
    }
}
