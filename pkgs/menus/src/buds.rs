//! Galaxy Buds: connection, audio profile and what GalaxyBudsClient can do with them
//!
//! What Bluetooth and PipeWire know is there in a moment and comes first, with the row to connect. The app starts
//! a .NET runtime for each question, so its charges and actions follow. A choice closes the window and runs after.
use crate::common::{notify, prelude::*, row, run};
use serde_json::Value;

const LIMIT: Duration = Duration::from_secs(5);
/// Connecting tries twice and waits for the audio device
const CONNECT_LIMIT: Duration = Duration::from_secs(120);
const NAME: &str = "Galaxy Buds";
const SERVICE: &str = "me.timschneeberger.GalaxyBudsClient";
const UNIT: &str = "galaxy-buds-client.service";
/// Rows of our own do these
const SKIPPED: [&str; 5] = ["None", "Connect", "Disconnect", "ToggleManagerVisibility", "ToggleVisibility"];

#[derive(Deserialize, Clone)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
    /// The address of the buds. Without it, or if they are not paired, the first device with `buds` in its line
    pub device: Option<String>,
    pub bluetoothctl: String,
    pub pw_dump: String,
    pub pw_metadata: String,
    pub busctl: String,
    pub systemctl: String,
    pub galaxy_buds: String,
    /// The script `connect-galaxy-buds`, which says itself how it went
    pub connect: String,
}

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let mut menu = Menu { shell, settings, jobs: 0, closed: false, buds: None, app: None, actions: None, profiles: None, codec: false, troubles: vec![], then: None };
    menu.show();
    let settings = menu.settings.clone();
    menu.job(move || Found::Buds(buds(&settings)));
    let settings = menu.settings.clone();
    menu.job(move || Found::App(app(&settings)));
    for event in events {
        match event {
            Event::Shell(FromShell::Pick(pick)) => menu.pick(&pick),
            Event::Shell(FromShell::Back(_)) => { menu.codec = false; menu.main_changed() }
            Event::Shell(FromShell::Closed(closed)) => {
                menu.closed = true;
                if closed.reason == Reason::Picked && let Some(then) = menu.then.take() { menu.after(then) }
            }
            Event::Done(_, found) => { menu.jobs -= 1; if !menu.closed { menu.found(take(found)) } }
            _ => {}
        }
        // The limit of a program that hangs ends with us
        if menu.closed && menu.jobs == 0 { return }
    }
}

struct Menu {
    shell: Shell,
    settings: Settings,
    /// How many are not done
    jobs: usize,
    closed: bool,
    // `None` until it is known
    buds: Option<Buds>,
    app: Option<App>,
    actions: Option<Vec<(String, String)>>,
    profiles: Option<Vec<Profile>>,
    /// The page of the audio profiles is open
    codec: bool,
    /// What the main page could not find out, and why
    troubles: Vec<String>,
    then: Option<Then>,
}

/// What Bluetooth and PipeWire know
#[derive(Default)]
struct Buds { address: String, name: Option<String>, connected: bool, charge: Option<u8>, audio: Option<Audio>, troubles: Vec<String> }
#[derive(Default, Debug, PartialEq)]
struct Audio { codec: Option<String>, default: bool }
/// What GalaxyBudsClient knows
#[derive(Default)]
struct App { runs: bool, connected: bool, charges: Vec<(&'static str, i64)>, trouble: Option<String> }
#[derive(Debug, PartialEq)]
struct Profile { name: String, title: String, hint: String, current: bool }

enum Found { Buds(Buds), App(App), Actions(Result<Vec<(String, String)>, String>), Profiles(Result<Vec<Profile>, RunError>) }

/// What to do as soon as the window is gone
enum Then { Connect, Disconnect, Profile(String), Action(String), Battery, Open, Tray }

impl Menu {
    fn job(&mut self, work: impl FnOnce() -> Found + Send + 'static) {
        self.jobs += 1;
        job(&self.shell.events(), 0, work);
    }

    fn name(&self) -> &str { self.buds.as_ref().and_then(|buds| buds.name.as_deref()).unwrap_or(NAME) }
    fn app_runs(&self) -> bool { self.app.as_ref().is_some_and(|app| app.runs) }
    fn app_connected(&self) -> bool { self.app.as_ref().is_some_and(|app| app.connected) }
    fn connected(&self) -> bool { self.buds.as_ref().is_some_and(|buds| buds.connected) }

    fn show(&self) {
        let (view, rows) = if self.codec { self.codec_page() } else { self.main_page() };
        self.shell.view(view);
        self.shell.set(rows);
    }

    fn main_page(&self) -> (View, Vec<Row>) {
        let near = self.connected() || self.app_connected();
        let off = self.buds.is_some() && self.app.is_some() && !near;
        let charges = self.app.as_ref().filter(|_| self.connected()).map(|app| &app.charges[..]).unwrap_or_default();
        // The one that Bluetooth knows has the place until the app says more, so that nothing moves then
        let one = self.buds.as_ref().filter(|buds| buds.connected && charges.is_empty()).and_then(|buds| buds.charge).map(|charge| ("Battery", charge.into()));
        let charges: Vec<_> = charges.iter().copied().chain(one).collect();
        let status = self.buds.as_ref().map(|buds| {
            if !buds.connected { return "Disconnected".into() }
            buds.audio.as_ref().and_then(|audio| audio.codec.clone()).unwrap_or_default()
        });
        let view = View {
            id: "main".into(),
            search: Search::Title,
            accent: if off { Accent::Off } else { Accent::default() },
            icon: Icon::name(if off { "headphones-off" } else { "headphones" }),
            placeholder: Some(format!("{}…", self.name())),
            status: status.filter(|status| !status.is_empty()),
            body: Some(charges).filter(|charges| !charges.is_empty()).map(|charges| Body {
                text: Some(charges.iter().map(|(bud, charge)| format!("{bud} {charge}%")).collect::<Vec<_>>().join(" · ")),
                size: Size::Large, ..Default::default()
            }),
            busy: self.buds.is_none() || self.app.is_none() || self.app_runs() && near && self.actions.is_none(),
            ..Default::default()
        };
        // Without these nobody knows what comes first
        (view, self.buds.as_ref().map(|buds| self.main_rows(buds)).unwrap_or_default())
    }

    fn main_rows(&self, buds: &Buds) -> Vec<Row> {
        let mut rows = vec![];
        let default = buds.audio.as_ref().is_some_and(|audio| audio.default);
        if !buds.connected { rows.push(row("connect", "connect", "Connect", "")) }
        else if !default { rows.push(row("connect", "connect", "Connect and switch audio", "")) }
        if buds.connected { rows.push(row("disconnect", "disconnect", "Disconnect", "")) }

        if let Some(audio) = &buds.audio { rows.push(row("codec", "speaker", "Switch audio codec", audio.codec.as_deref().unwrap_or_default())) }
        rows.push(row("open", "settings", "Open GalaxyBudsClient", ""));

        // What the app says comes later, and must not move the rows that are there already
        if self.app.as_ref().is_some_and(|app| !app.runs) { rows.push(row("tray", "start", "Start in the tray", "GalaxyBudsClient")) }
        let actions = self.actions.as_deref().unwrap_or_default();
        rows.extend(actions.iter().map(|(id, title)| row(&format!("action:{id}"), icon(id), title, "")));
        if self.app_connected() && self.actions.is_some() && !actions.iter().any(|(id, _)| id == "ShowBatteryPopup" || id == "DisplayBatteryPopup") {
            rows.push(row("battery", "battery", "Show battery popup", ""));
        }
        rows
    }

    fn codec_page(&self) -> (View, Vec<Row>) {
        let view = View {
            id: "codec".into(),
            parent: Some("main".into()),
            search: Search::Title,
            icon: Icon::name("speaker"),
            placeholder: Some("Audio Profile…".into()),
            status: Some(self.name().into()),
            empty: Some("No audio profiles right now".into()),
            busy: self.profiles.is_none(),
            ..Default::default()
        };
        let rows = self.profiles.iter().flatten().map(|profile| {
            let hint = if !profile.current { profile.hint.clone() } else if profile.hint.is_empty() { "Active".into() } else { format!("Active · {}", profile.hint) };
            Row {
                keywords: Some(profile.hint.clone()).filter(|hint| !hint.is_empty()),
                state: if profile.current { vec![State::Active] } else { vec![] },
                ..row(&profile.name, if profile.current { "chosen" } else { "choice" }, &profile.title, &hint)
            }
        }).collect();
        (view, rows)
    }

    fn found(&mut self, found: Found) {
        match found {
            Found::Buds(mut buds) => {
                self.troubles.append(&mut buds.troubles);
                self.buds = Some(buds);
                self.ask_actions();
                self.main_changed();
            }
            Found::App(mut app) => {
                self.troubles.extend(app.trouble.take());
                self.app = Some(app);
                self.ask_actions();
                self.main_changed();
            }
            Found::Actions(actions) => {
                if let Err(why) = &actions { self.troubles.push(because("GalaxyBudsClient did not list its actions", why)) }
                self.actions = Some(actions.unwrap_or_default());
                self.main_changed();
            }
            // The user went back
            Found::Profiles(_) if !self.codec => {}
            Found::Profiles(profiles) => {
                let trouble = profiles.as_ref().err().map(|error| format!("Could not read the audio profiles: {error}"));
                self.profiles = Some(profiles.unwrap_or_default());
                self.show();
                if let Some(trouble) = trouble { self.shell.error(trouble); }
            }
        }
    }
    fn main_changed(&self) {
        if self.codec { return }
        // Before the page, as an error also says that nothing is worked on any more
        if !self.troubles.is_empty() { self.shell.error(self.troubles.join(" · ")); }
        self.show();
    }

    /// They only matter if the buds are here
    fn ask_actions(&mut self) {
        if self.buds.is_none() || !self.app_runs() || !(self.connected() || self.app_connected()) { return }
        let app = self.settings.galaxy_buds.clone();
        self.job(move || Found::Actions(client(&app, &["action", "--list"]).map(|output| actions(&output))));
    }

    fn pick(&mut self, pick: &Pick) {
        let then = match pick.id.as_str() {
            "" => return,
            profile if pick.view == "codec" => Then::Profile(profile.into()),
            "codec" => {
                self.codec = true;
                self.profiles = None;
                self.show();
                let (program, address) = (self.settings.pw_dump.clone(), self.buds.as_ref().map(|buds| buds.address.clone()).unwrap_or_default());
                // As they are now, not when the menu was opened
                self.job(move || Found::Profiles(dump(&program).map(|dump| profiles(&dump, &address))));
                return;
            }
            "connect" => Then::Connect,
            "disconnect" => Then::Disconnect,
            "battery" => Then::Battery,
            "open" => Then::Open,
            "tray" => Then::Tray,
            id => match id.strip_prefix("action:") { Some(action) => Then::Action(action.into()), None => return },
        };
        self.then = Some(then);
        self.shell.close();
    }

    /// The window is gone
    fn after(&self, then: Then) {
        let (app, name) = (&self.settings.galaxy_buds, self.name());
        match then {
            Then::Connect => self.connect(&["connect"], &format!("Could not switch the audio to {name}")),
            Then::Disconnect => self.connect(&["disconnect"], &format!("Could not disconnect {name}")),
            Then::Profile(profile) => self.connect(&["profile", &profile], &format!("Could not switch the codec of {name}")),
            Then::Action(id) => if let Err(why) = client(app, &["action", "--execute", &id]) {
                self.failed("GalaxyBudsClient action failed", if why.is_empty() { &id } else { &why });
            },
            Then::Battery => { let _ = client(app, &["app", "--show-battery-popup"]); }
            // Asked again, as it may not have said yet that it runs, and may have ended since
            Then::Open => if !runs(&self.settings) || client(app, &["app", "--activate-window"]).is_err() { self.start(&[app]); },
            Then::Tray => {
                let systemctl = |args: &[&str]| run::run(&[&[self.settings.systemctl.as_str(), "--user"], args].concat(), None, LIMIT);
                let started = if systemctl(&["list-unit-files", UNIT]).is_ok_and(|output| output.stdout.contains(UNIT)) {
                    systemctl(&["start", UNIT]).map_err(|error| self.failed("Could not start GalaxyBudsClient", &error.to_string())).is_ok()
                } else {
                    self.start(&[app, "/StartMinimized"])
                };
                if started { self.say(Urgency::Low, 3500, "nix-mascot-with-headphones", "GalaxyBudsClient started", "Running minimized in the system tray") }
            }
        }
    }

    fn start(&self, argv: &[&str]) -> bool {
        run::detached(argv).map_err(|error| self.failed("Could not start GalaxyBudsClient", &error.to_string())).is_ok()
    }

    /// The script tells how it went and ends with 1 if that was nothing good. With anything else, or with errors of
    /// the programs it runs, it ended before it could say something
    fn connect(&self, args: &[&str], title: &str) {
        match run::run(&[&[self.settings.connect.as_str()], args].concat(), None, CONNECT_LIMIT) {
            Ok(_) => {}
            Err(RunError::Failed { code: 1, stderr, .. }) if stderr.trim().is_empty() => {}
            Err(error) => self.failed(title, &error.to_string()),
        }
    }

    fn failed(&self, title: &str, body: &str) { self.say(Urgency::Normal, 5000, "nix-mascot-panicked", title, body) }
    fn say(&self, urgency: Urgency, ms: u32, icon: &str, title: &str, body: &str) {
        notify::send(&self.settings.common, Notice { title, body, urgency, icon, ms, transient: true, tag: "connect-galaxy-buds", ..Default::default() });
    }
}

/// By the name of the action, as its title is in the language of the app
fn icon(action: &str) -> &'static str {
    let icons: [(&[&str], &str); 9] = [
        (&["Anc", "NoiseControl", "Nc"], "noise-control"), (&["Ambient"], "volume"), (&["Equalizer", "Eq"], "equalizer"), (&["Touch", "Lock"], "touch"),
        (&["Conversation", "Voice"], "voice"), (&["Find"], "find"), (&["Pair"], "bluetooth"), (&["Battery", "Popup"], "battery"), (&["Play", "Pause", "Media"], "play-pause"),
    ];
    icons.into_iter().find(|(words, _)| words.iter().any(|word| action.contains(word))).map_or("headphones", |(_, icon)| icon)
}

// ---- Bluetooth

fn buds(settings: &Settings) -> Buds {
    let ask = |args: &[&str]| run::run(&[&[settings.bluetoothctl.as_str()], args].concat(), None, LIMIT);
    // Without a service that runs it waits for one. Without a controller it fails, but connecting may turn it on
    let failed = |error: RunError| Buds { troubles: vec![if error == RunError::Timeout { "Bluetooth did not answer in time".into() } else { because("Bluetooth is not available", &why(error)) }], ..Default::default() };
    let devices = match ask(&["devices"]) { Ok(output) => output.stdout, Err(error) => return failed(error) };
    let Some(address) = device(&devices, settings.device.as_deref()) else { return Buds::default() };
    let mut buds = ask(&["info", &address]).map_or_else(failed, |output| about(&output.stdout));
    if buds.connected {
        let mut trouble = |error: RunError| buds.troubles.push(because("Could not read the audio devices", &why(error)));
        match dump(&settings.pw_dump) {
            Ok(dump) => buds.audio = audio(&dump, &address, || default_sink(&settings.pw_metadata).unwrap_or_else(|error| { trouble(error); None })),
            Err(error) => trouble(error),
        }
    }
    buds.address = address;
    buds
}

/// `Device 00:11:22:33:44:55 The Name`
fn device(devices: &str, wanted: Option<&str>) -> Option<String> {
    let address = |line: &str| line.strip_prefix("Device ").and_then(|line| line.split_whitespace().next()).map(String::from);
    let ours = devices.lines().filter_map(address).find(|address| wanted.is_some_and(|wanted| wanted.eq_ignore_ascii_case(address)));
    ours.or_else(|| devices.lines().filter(|line| line.to_lowercase().contains("buds")).find_map(address))
}

fn about(info: &str) -> Buds {
    let value = |key: &str| info.lines().find_map(|line| line.trim_start().strip_prefix(key)?.strip_prefix(':')).map(str::trim);
    Buds {
        name: value("Alias").map(|name| name.chars().map(|c| if c.is_control() { ' ' } else { c }).collect()).filter(|name: &String| !name.is_empty()),
        connected: value("Connected") == Some("yes"),
        // `0x50 (80)`
        charge: value("Battery Percentage").and_then(|charge| charge.split_once('(')?.1.split_once(')')?.0.parse().ok()),
        ..Default::default()
    }
}

// ---- PipeWire

fn dump(program: &str) -> Result<Vec<Value>, RunError> {
    let output = run::run(&[program], None, LIMIT)?;
    serde_json::from_str(&output.stdout).map_err(|_| RunError::new("The answer of PipeWire is not readable"))
}
fn card<'a>(dump: &'a [Value], address: &str) -> Option<&'a Value> {
    dump.iter().find(|object| object["type"] == "PipeWire:Interface:Device" && object["info"]["props"]["api.bluez5.address"].as_str().is_some_and(|other| other.eq_ignore_ascii_case(address)))
}
/// A number of PipeWire, which is a text in some properties
fn number(value: &Value) -> Option<u64> { value.as_u64().or_else(|| value.as_str()?.parse().ok()) }

fn audio(dump: &[Value], address: &str, default: impl FnOnce() -> Option<String>) -> Option<Audio> {
    let card = card(dump, address)?;
    let id = number(&card["id"])?;
    let sink = dump.iter().map(|object| (object, &object["info"]["props"]))
        .find(|(object, props)| object["type"] == "PipeWire:Interface:Node" && number(&props["device.id"]) == Some(id) && props["media.class"] == "Audio/Sink")
        .and_then(|(_, props)| props["node.name"].as_str());
    // `High Fidelity Playback (A2DP Sink, codec AAC)`
    let codec = card["info"]["params"]["Profile"][0]["description"].as_str().and_then(|text| Some(text.rsplit_once("codec ")?.1.split_once(')')?.0.to_string()));
    Some(Audio { codec: codec.filter(|codec| !codec.is_empty()), default: sink.is_some_and(|sink| default().as_deref() == Some(sink)) })
}
fn default_sink(program: &str) -> Result<Option<String>, RunError> { run::run(&[program, "-n", "default", "0", "default.audio.sink"], None, LIMIT).map(|output| sink_name(&output.stdout)) }
/// `update: id:0 key:'default.audio.sink' value:'{"name":"the.sink"}' type:'Spa:String:JSON'`
fn sink_name(output: &str) -> Option<String> {
    output.lines().find_map(|line| Some(line.split_once("\"name\"")?.1.trim_start().strip_prefix(':')?.trim_start().strip_prefix('"')?.split_once('"')?.0.to_string()))
}

fn profiles(dump: &[Value], address: &str) -> Vec<Profile> {
    let Some(params) = card(dump, address).map(|card| &card["info"]["params"]) else { return vec![] };
    let current = params["Profile"][0]["name"].as_str();
    let mut all: Vec<_> = params["EnumProfile"].as_array().into_iter().flatten().filter(|profile| profile["available"] != "no").collect();
    all.sort_by_key(|profile| std::cmp::Reverse(profile["priority"].as_i64().unwrap_or(0)));
    all.into_iter().filter_map(|profile| {
        let name = profile["name"].as_str().filter(|name| !name.is_empty() && *name != "off")?;
        let text = profile["description"].as_str().unwrap_or(name);
        let (title, hint) = text.strip_suffix(')').and_then(|text| text.rsplit_once(" (")).unwrap_or((text, ""));
        Some(Profile { name: name.into(), title: title.into(), hint: hint.into(), current: current == Some(name) })
    }).collect()
}

// ---- GalaxyBudsClient

/// What it prints, or why it did not work. It ends with 0 also if it did not
fn client(program: &str, args: &[&str]) -> Result<String, String> {
    let output = asked(program, args)?;
    match output.stderr.lines().find(|line| line.trim_start().starts_with("error:")) { Some(line) => Err(plain(line)), None => Ok(output.stdout) }
}
/// Only an error if there is no answer at all
fn asked(program: &str, args: &[&str]) -> Result<run::Output, String> {
    run::run(&[&[program], args].concat(), None, LIMIT).map_err(why)
}
/// Empty if the program did not say it. bluetoothctl says it in its output
fn why(error: RunError) -> String { if let RunError::Failed { stdout, stderr, .. } = error { plain(if stderr.trim().is_empty() { &stdout } else { &stderr }) } else { error.to_string() } }
/// One line for the window
fn because(what: &str, why: &str) -> String { why.lines().map(str::trim).find(|line| !line.is_empty()).map_or(what.into(), |why| format!("{what}: {why}")) }
fn plain(error: &str) -> String { let error = error.trim(); error.strip_prefix("error:").unwrap_or(error).trim().into() }

fn runs(settings: &Settings) -> bool { run::run(&[&settings.busctl, "--user", "status", SERVICE], None, LIMIT).is_ok() }
fn app(settings: &Settings) -> App {
    if !runs(settings) { return App::default() }
    // That it is not connected to the buds is an answer
    let (known, trouble) = match asked(&settings.galaxy_buds, &["device", "--get-all", "--json"]) {
        Ok(output) => (serde_json::from_str::<Value>(&output.stdout).ok().filter(Value::is_object), None),
        Err(why) => (None, Some(because("GalaxyBudsClient did not say how the buds are", &why))),
    };
    // -1 if it does not know one
    let charge = |(name, key): (&'static str, &str)| Some((name, known.as_ref()?[key].as_i64().filter(|charge| (1..=100).contains(charge))?));
    App { runs: true, connected: known.is_some(), charges: [("Left", "BatteryLeft"), ("Right", "BatteryRight"), ("Case", "BatteryCase")].into_iter().filter_map(charge).collect(), trouble }
}

/// The id and the title of each action, each id once
fn actions(output: &str) -> Vec<(String, String)> {
    let mut all: Vec<(String, String)> = vec![];
    for (id, title) in output.lines().filter_map(action) {
        if !SKIPPED.contains(&id.as_str()) && !all.iter().any(|(other, _)| *other == id) { all.push((id, title)) }
    }
    all
}
/// `AncToggle: Toggle noise cancelling`. Other versions may write `Id - text`, `Id  text` or only the id
fn action(line: &str) -> Option<(String, String)> {
    let line = line.trim();
    if ["GalaxyBudsClient", "Copyright", "error:", "[", "Available", "Usage:", "-"].iter().any(|start| line.starts_with(start)) { return None }
    let (id, rest) = line.split_at(line.find(|c: char| !c.is_ascii_alphanumeric() && c != '_').unwrap_or(line.len()));
    if id.len() < 2 || !id.starts_with(|c: char| c.is_ascii_alphabetic()) { return None }
    let text = rest.trim_start();
    let title = if rest.is_empty() { words(id) }
        else if let Some(title) = text.strip_prefix([':', '|', '-']) { title.trim_start().into() }
        else if rest.chars().take_while(|c| c.is_whitespace()).count() > 1 { text.into() }
        else { return None };
    (!title.is_empty()).then(|| (id.into(), title))
}
/// `AncToggle` as `Anc Toggle`
fn words(id: &str) -> String {
    let mut text = String::new();
    for c in id.chars() {
        if c.is_ascii_uppercase() && text.ends_with(|before: char| before.is_ascii_lowercase() || before.is_ascii_digit()) { text.push(' ') }
        text.push(c);
    }
    text
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn devices() {
        let list = "Device 00:00:00:00:00:01 Keyboard\nDevice 00:00:00:00:00:02 My BUDS\nDevice AA:00:00:00:00:03 Buds Pro\n";
        assert_eq!(device(list, Some("aa:00:00:00:00:03")).as_deref(), Some("AA:00:00:00:00:03"));
        for other in [None, Some("aa:00:00:00:00:04")] { assert_eq!(device(list, other).as_deref(), Some("00:00:00:00:00:02")) }
        assert_eq!(device("Device 00:00:00:00:00:01 Keyboard\nbuds\n", None), None);
    }

    #[test]
    fn about_a_device() {
        let all = about("Device 00:00:00:00:00:02 (public)\n\tName: Buds\n\tAlias: Buds: the \u{7}second\n\tPaired: yes\n\tConnected: yes\n\tBattery Percentage: 0x50 (80)\n");
        assert_eq!((all.name.as_deref(), all.connected, all.charge), (Some("Buds: the  second"), true, Some(80)));
        let none = about("\tAlias: \n\tConnected: no\n");
        assert_eq!((none.name, none.connected, none.charge), (None, false, None));
    }

    fn a_dump(description: &str) -> Vec<Value> {
        vec![
            json!({"id": 1, "type": "PipeWire:Interface:Core", "info": null}),
            json!({"id": 7, "type": "PipeWire:Interface:Device", "info": {"props": {"api.bluez5.address": "AA:BB"}, "params": {
                "Profile": [{"name": "a2dp-sink", "description": description}],
                "EnumProfile": [
                    {"name": "off", "description": "Off", "available": "yes", "priority": 99},
                    {"name": "low", "description": "Plain", "priority": 1},
                    {"name": "a2dp-sink", "description": description, "available": "unknown", "priority": 20},
                    {"name": "gone", "description": "Gone", "available": "no", "priority": 50},
                    {"name": "bap", "description": "A (b) (c, d)", "available": "yes", "priority": 30},
                ],
            }}}),
            json!({"id": 8, "type": "PipeWire:Interface:Node", "info": {"props": {"device.id": 7, "media.class": "Audio/Source", "node.name": "in"}}}),
            json!({"id": 9, "type": "PipeWire:Interface:Node", "info": {"props": {"device.id": "7", "media.class": "Audio/Sink", "node.name": "out"}}}),
        ]
    }

    #[test]
    fn pipewire() {
        let dump = a_dump("High Fidelity Playback (A2DP Sink, codec SBC-XQ)");
        assert_eq!(audio(&dump, "aa:bb", || Some("out".into())), Some(Audio { codec: Some("SBC-XQ".into()), default: true }));
        assert!(!audio(&dump, "aa:bb", || Some("in".into())).unwrap().default);
        assert_eq!(audio(&a_dump("Headset"), "aa:bb", || None), Some(Audio::default()));
        assert_eq!(audio(&dump, "aa:cc", || None), None);
        assert_eq!(audio(&[], "aa:bb", || None), None);
        assert_eq!(sink_name("Found \"default\" metadata 41\nupdate: id:0 key:'default.audio.sink' value:'{ \"name\": \"out.1\" }' type:'Spa:String:JSON'\n").as_deref(), Some("out.1"));
        assert_eq!(sink_name("Found \"default\" metadata 41\n"), None);
    }

    #[test]
    fn the_profiles() {
        let dump = a_dump("High Fidelity Playback (A2DP Sink, codec AAC)");
        let all: Vec<_> = profiles(&dump, "aa:bb").into_iter().map(|p| (p.name, p.title, p.hint, p.current)).collect();
        assert_eq!(all, [("bap", "A (b)", "c, d", false), ("a2dp-sink", "High Fidelity Playback", "A2DP Sink, codec AAC", true), ("low", "Plain", "", false)].map(|(a, b, c, d)| (a.into(), b.into(), c.into(), d)));
        assert_eq!(profiles(&dump, "other"), []);
    }

    #[test]
    fn lines_of_actions() {
        let list = "GalaxyBudsClient 1.0\nCopyright x\n\nAvailable actions:\n[12:00] log\nerror: x\n-x\nNone: Nothing\nConnect: Connect\nAncToggle: Rauschunterdrückung: an/aus\n  LockTouchpadToggle - Lock\nPlay  Play it\nEqNext2Preset\nPause Pause it\nFoo:\nToggleVisibility: x\nAncToggle: twice\nStartFind | Lock\n";
        assert_eq!(actions(list), [("AncToggle", "Rauschunterdrückung: an/aus"), ("LockTouchpadToggle", "Lock"), ("Play", "Play it"), ("EqNext2Preset", "Eq Next2 Preset"), ("StartFind", "Lock")].map(|(a, b)| (a.to_string(), b.to_string())));
    }

    #[test]
    fn icons() {
        for (action, expected) in [
            ("SwitchAncOne", "noise-control"), ("AmbientVolumeUp", "volume"), ("EqualizerNextPreset", "equalizer"), ("ToggleDoubleEdgeTouch", "touch"), ("ToggleConversationDetect", "voice"),
            ("StopFind", "find"), ("PairingMode", "bluetooth"), ("ShowBatteryPopup", "battery"), ("TogglePlayPause", "play-pause"), ("Other", "headphones"),
        ] { assert_eq!(icon(action), expected, "{action}") }
    }
}
