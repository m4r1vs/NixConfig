//! Performance mode of this machine: four tiles, and the battery in the field. The script `powermode` does all the
//! work, also its notifications
use crate::common::{notify, prelude::*, run};
use std::{fs, path::{Path, PathBuf}};

#[derive(Deserialize)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
    /// `powermode query` prints the mode, `powermode MODE` sets it
    pub powermode: String,
    /// /sys/class/power_supply
    pub power_supply: PathBuf,
}

/// What `powermode` takes, what `powermode query` prints, which is the name of the icon too, and the title
const MODES: [(&str, &str, &str); 4] = [("performance", "performance", "Performance"), ("auto", "balanced", "Auto"), ("light", "power-saver", "Light"), ("very-light", "very-light", "Very Light")];
const FAILED: &str = "Could not change the power mode";

const BATTERY: u64 = 0;
const QUERY: u64 = 1;
const RUN: u64 = 2;
/// The answer about the mode takes longer than the window waits for its rows
const LATE: u64 = 3;
/// And the number of the try
const SLOW: u64 = 10;
/// Very Light waits for the services that it stops. The window does not
const PATIENCE: Duration = Duration::from_secs(3);
const LIMIT: Duration = Duration::from_secs(180);

#[derive(Default)]
struct Page {
    battery: Option<(String, String)>,
    /// `None` until there is an answer
    asked: Option<Result<Option<usize>, RunError>>,
    running: Option<usize>,
}

impl Page {
    fn view(&self) -> View {
        let status = match (&self.asked, &self.battery) { (Some(Err(_)), _) => Some("Power profiles are not available".into()), (_, battery) => battery.as_ref().map(|(text, _)| text.clone()) };
        View {
            id: "main".into(), layout: Layout::Tiles, columns: 4, search: Search::Title, placeholder: Some("Power Mode…".into()), status,
            icon: Icon::name(self.battery.as_ref().map_or("battery", |(_, icon)| icon)), busy: self.asked.is_none() || self.running.is_some(), ..Default::default()
        }
    }
    fn current(&self) -> Option<usize> { self.asked.as_ref()?.as_ref().ok().copied()? }
    fn rows(&self) -> Vec<Row> {
        MODES.iter().enumerate().map(|(i, (mode, name, title))| {
            let current = self.current() == Some(i);
            let mut state = vec![];
            if current { state.push(State::Active) }
            if self.running == Some(i) { state.push(State::Busy) }
            Row { icon: Icon::name(name), hint: current.then(|| "Active".into()), state, ..Row::new(*mode, *title) }
        }).collect()
    }
}

/// `80% · Discharging` and the icon for it. Without a battery it is the power supply
fn battery(supplies: &Path) -> Option<(String, String)> {
    let mut all: Vec<PathBuf> = fs::read_dir(supplies).ok()?.flatten().map(|entry| entry.path()).collect();
    all.sort();
    let named = |starts: &'static [&str]| all.iter().filter(move |path| path.file_name().and_then(|name| name.to_str()).is_some_and(|name| starts.iter().any(|start| name.starts_with(start))));
    let read = |path: &Path, name: &str| fs::read_to_string(path.join(name)).ok().map(|text| text.trim().to_string());
    for path in named(&["BAT"]) {
        let Some(level) = read(path, "capacity").and_then(|text| text.parse::<u32>().ok()) else { continue };
        let state = read(path, "status").unwrap_or_default();
        let icon = match state.as_str() {
            "Charging" => "battery-charging".into(),
            "Not charging" | "Full" => "plug".into(),
            _ => format!("battery-{}", (level / 10 * 10).clamp(10, 100)),
        };
        return Some((if state.is_empty() { format!("{level}%") } else { format!("{level}% · {state}") }, icon));
    }
    named(&["AC", "ADP"]).any(|path| read(path, "online").as_deref() == Some("1")).then(|| ("AC Power".into(), "plug".into()))
}

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let mut page = Page::default();
    // No tiles before the mode is known: the shell would select the first one, and Enter would set a mode that nobody has
    // chosen. The window waits 40 ms for its rows, and the answer is mostly faster. It is only busy if not
    shell.view(View { busy: false, ..page.view() });
    job(&shell.events(), LATE, || std::thread::sleep(Duration::from_millis(30)));
    let supplies = settings.power_supply.clone();
    job(&shell.events(), BATTERY, move || battery(&supplies));
    let query = [settings.powermode.clone(), "query".into()];
    job(&shell.events(), QUERY, move || run::run(&query, None, Duration::from_secs(2)).map(|output| MODES.iter().position(|(_, name, _)| *name == output.stdout.trim())));

    let (mut tries, mut late) = (SLOW, false);
    for event in &events {
        match event {
            Event::Shell(FromShell::Pick(pick)) if page.running.is_none() => {
                let Some(mode) = MODES.iter().position(|(mode, ..)| *mode == pick.id).filter(|_| page.asked.is_some()) else { continue };
                page.running = Some(mode);
                tries += 1;
                let argv = [settings.powermode.clone(), MODES[mode].0.into()];
                job(&shell.events(), RUN, move || run::run(&argv, None, LIMIT));
                job(&shell.events(), tries, || std::thread::sleep(PATIENCE));
                shell.view(page.view());
                shell.set(page.rows());
            }
            Event::Shell(FromShell::Closed(_)) if page.running.is_none() => return,
            // Busy only if the mode is late
            Event::Done(BATTERY, found) => { page.battery = take(found); shell.view(View { busy: page.running.is_some() || late && page.asked.is_none(), ..page.view() }); }
            Event::Done(LATE, _) => { late = true; if page.asked.is_none() { shell.view(page.view()); } }
            Event::Done(QUERY, answer) => {
                page.asked = Some(take(answer));
                shell.view(View { select: page.current().map(|mode| MODES[mode].0.into()), ..page.view() });
                shell.set(page.rows());
            }
            Event::Done(RUN, ended) => {
                page.running = None;
                match take::<Result<run::Output, RunError>>(ended) {
                    Ok(_) => { shell.close(); }
                    Err(_) if shell.is_closed() => notify::send(&settings.common, Notice { title: FAILED, icon: "nix-mascot-confused", urgency: Urgency::Critical, ..Default::default() }),
                    Err(_) => { shell.view(page.view()); shell.set(page.rows()); shell.error(FAILED); }
                }
                if shell.is_closed() { return }
            }
            Event::Done(number, _) if number == tries && page.running.is_some() => { shell.close(); }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::common::test::fakes;

    #[test]
    fn what_the_field_says_about_the_power() {
        let fakes = fakes();
        let dir = fakes.dir().join("supplies");
        assert_eq!(battery(&dir), None);
        let put = |file: &str, text: &str| { let path = dir.join(file); fs::create_dir_all(path.parent().unwrap()).unwrap(); fs::write(path, text).unwrap() };
        let says = |text: &str, icon: &str| assert_eq!(battery(&dir), Some((text.into(), icon.into())));
        put("ADP1/online", "0\n");
        put("hidpp_battery_0/capacity", "55\n");
        assert_eq!(battery(&dir), None);
        put("ADP1/online", "1\n");
        says("AC Power", "plug");
        put("BAT0/capacity", "unknown\n");
        says("AC Power", "plug");
        put("BAT1/capacity", "7\n");
        says("7%", "battery-10");
        put("BAT1/status", "Discharging\n");
        for (level, icon) in [("19", "battery-10"), ("20", "battery-20"), ("99", "battery-90"), ("100", "battery-100"), ("104", "battery-100")] {
            put("BAT1/capacity", level);
            says(&format!("{level}% · Discharging"), icon);
        }
        for (state, icon) in [("Charging", "battery-charging"), ("Not charging", "plug"), ("Full", "plug")] {
            put("BAT1/status", state);
            says(&format!("104% · {state}"), icon);
        }
    }
}
