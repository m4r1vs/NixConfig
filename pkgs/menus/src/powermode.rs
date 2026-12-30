//! Performance mode of this machine: four tiles, the battery in the field, and real observed drain curves when on
//! battery. The script `powermode` does all the work, also its notifications.
use crate::common::{notify, prelude::*, run, state, time};
use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
};

#[derive(Deserialize)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
    /// `powermode query` prints the mode, `powermode MODE` sets it
    pub powermode: String,
    /// /sys/class/power_supply
    pub power_supply: PathBuf,
    /// `~/.local/state/powermode/battery.json` written by the battery drain collector
    #[serde(default)]
    pub battery_state: Option<PathBuf>,
}

#[derive(Deserialize, Default, Clone)]
struct BatteryState {
    #[serde(default)]
    samples: Vec<Sample>,
    #[serde(default)]
    modes: BTreeMap<String, ModeDrain>,
}

#[derive(Deserialize, Clone)]
struct Sample {
    ts: i64,
    pct: f64,
    #[serde(default)]
    charging: bool,
}

#[derive(Deserialize, Clone, Copy)]
struct ModeDrain {
    pct_per_hour: f64,
    observed_secs: u64,
}

struct Power {
    text: String,
    icon: String,
    discharging: bool,
    level: Option<f64>,
}

/// What `powermode` takes, what `powermode query` prints, which is the name of the icon too, and the title
const MODES: [(&str, &str, &str); 4] = [
    ("performance", "performance", "Performance"),
    ("auto", "balanced", "Auto"),
    ("light", "power-saver", "Light"),
    ("very-light", "very-light", "Very Light"),
];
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

/// Minutes between two points of the line, and how many of them are before and after now: 4 h and 12 h
const STEP: i64 = 10;
const PAST: i64 = 24;
const NEXT: i64 = 72;
/// Rolling history window (4 h), max gap within a continuous discharge segment (25 min), and min observed drain (15 min)
const MAX_HISTORY_SECS: i64 = 4 * 3600;
const SEGMENT_GAP_SECS: i64 = 25 * 60;
const MIN_OBSERVED_SECS: u64 = 900;

#[derive(Default)]
struct Page {
    discharging: bool,
    /// Current battery percentage when discharging
    level: Option<f64>,
    /// Continuous trailing discharging `(timestamp, percent)` samples within the last 4 hours
    history: Vec<(i64, f64)>,
    /// Per-mode observed drain rates
    modes: BTreeMap<String, ModeDrain>,
    selected: Option<usize>,
    battery: Option<(String, String)>,
    /// `None` until there is an answer
    asked: Option<Result<Option<usize>, RunError>>,
    running: Option<usize>,
}

impl Page {
    fn has_chart(&self) -> bool {
        self.discharging && self.level.is_some() && self.history.len() >= 2
    }

    fn view(&self) -> View {
        let status = match (&self.asked, &self.battery) {
            (Some(Err(_)), _) => Some("Power profiles are not available".into()),
            (_, battery) => battery.as_ref().map(|(text, _)| text.clone()),
        };
        View {
            id: "main".into(),
            layout: Layout::Tiles,
            columns: 4,
            search: Search::Title,
            placeholder: Some("Power Mode…".into()),
            status,
            icon: Icon::name(self.battery.as_ref().map_or("battery", |(_, icon)| icon)),
            busy: self.asked.is_none() || self.running.is_some(),
            follow: self.has_chart(),
            body: self.body(),
            ..Default::default()
        }
    }

    /// Observed drain rate in percent/hour for `mode`, only when discharging and at least 15 min have been observed
    fn drain_rate(&self, mode: usize) -> Option<f64> {
        if !self.discharging {
            return None;
        }
        let (id, query_name, _) = MODES[mode];
        let drain = self.modes.get(id).or_else(|| self.modes.get(query_name))?;
        (drain.observed_secs >= MIN_OBSERVED_SECS
            && drain.pct_per_hour >= 0.2
            && drain.pct_per_hour.is_finite())
        .then_some(drain.pct_per_hour)
    }

    /// Estimated minutes until empty in `mode`, based solely on real observed drain
    fn lasts(&self, mode: usize) -> Option<f64> {
        let level = self.level?;
        let rate = self.drain_rate(mode)?;
        Some(level / rate * 60.0)
    }

    /// The battery curve of the last hours, plus the forecast after `now` once this mode has >= 15 min observed
    fn body(&self) -> Option<Body> {
        if !self.has_chart() {
            return None;
        }
        let mode = self.selected.or(self.current())?;
        let level = self.level?;
        let now = time::now();
        let mut points = self.history.clone();
        if points.last().is_none_or(|&(ts, _)| now > ts) {
            points.push((now, level));
        }
        let name = MODES[mode].2;

        if let Some(lasts) = self.lasts(mode) {
            let all = (PAST + NEXT) as f64;
            let line = (-PAST..=NEXT)
                .map(|i| {
                    if i <= 0 {
                        return sample_at(&points, now + i * STEP * 60) / 100.0;
                    }
                    let t = (i * STEP) as f64;
                    (level * (1.0 - t / lasts)).max(0.0) / 100.0
                })
                .collect();
            let place = |minutes: f64| (minutes / STEP as f64 + PAST as f64) / all;
            // To ten minutes of the clock, as nobody knows it better than that
            let end = now + (lasts * 60.0).round() as i64;
            let end = end + (5 - (time::of_day(end) + 5) % 10) * 60;
            let mut marks = vec![ChartMark {
                at: place(lasts).min(1.0),
                text: if place(lasts) <= 1.0 {
                    time::clock(end)
                } else {
                    String::new()
                },
                strong: true,
            }];
            // Every four hours of the clock
            let first = (240 - (time::of_day(now) - PAST * STEP).rem_euclid(240)) % 240;
            marks.extend(
                (0..5)
                    .map(|i| (first + i * 240 - PAST * STEP) as f64)
                    .filter(|m| place(*m) <= 1.0)
                    .map(|m| ChartMark {
                        at: place(m),
                        text: time::clock(now + m as i64 * 60),
                        strong: false,
                    }),
            );
            return Some(Body {
                caption: Some(name.into()),
                text: Some(format!("Lasts until about {}", time::clock(end))),
                size: Size::Large,
                chart: Some(Chart {
                    line,
                    now: PAST as f64 / all,
                    marks,
                }),
                ..Default::default()
            });
        }

        // Actual history only up to `now`: no fabricated forecast curve before 15 min of observations
        let line = (-PAST..=0)
            .map(|i| sample_at(&points, now + i * STEP * 60) / 100.0)
            .collect();
        let place = |minutes: f64| (minutes / STEP as f64 + PAST as f64) / PAST as f64;
        let mut marks = vec![ChartMark {
            at: 1.0,
            text: "Now".into(),
            strong: true,
        }];
        let first = (120 - (time::of_day(now) - PAST * STEP).rem_euclid(120)) % 120;
        marks.extend(
            (0..3)
                .map(|i| first + i * 120 - PAST * STEP)
                .filter(|&m| (-PAST * STEP..0).contains(&m))
                .map(|m| ChartMark {
                    at: place(m as f64),
                    text: time::clock(now + m * 60),
                    strong: false,
                }),
        );
        Some(Body {
            caption: Some(name.into()),
            text: Some(format!("{}% · learning drain rate", level.round() as i64)),
            size: Size::Large,
            chart: Some(Chart {
                line,
                now: 1.0,
                marks,
            }),
            ..Default::default()
        })
    }

    fn current(&self) -> Option<usize> {
        self.asked.as_ref()?.as_ref().ok().copied()?
    }

    fn rows(&self) -> Vec<Row> {
        MODES
            .iter()
            .enumerate()
            .map(|(i, (mode, name, title))| {
                let current = self.current() == Some(i);
                let mut state = vec![];
                if current {
                    state.push(State::Active)
                }
                if self.running == Some(i) {
                    state.push(State::Busy)
                }
                let lasts = self
                    .lasts(i)
                    .map(|m| time::span(((m / 10.0).round() as i64 * 10).max(10)));
                let hint = match (current, lasts) {
                    (true, Some(lasts)) => Some(format!("Active · {lasts}")),
                    (true, None) => Some("Active".into()),
                    (false, lasts) => lasts,
                };
                Row {
                    icon: Icon::name(name),
                    hint,
                    state,
                    ..Row::new(*mode, *title)
                }
            })
            .collect()
    }
}

/// Linear interpolation over sorted `(timestamp, percent)` points, clamped at the ends
fn sample_at(points: &[(i64, f64)], at: i64) -> f64 {
    let Some(&(first_ts, first_pct)) = points.first() else {
        return 0.0;
    };
    if at <= first_ts {
        return first_pct;
    }
    let &(last_ts, last_pct) = points.last().unwrap();
    if at >= last_ts {
        return last_pct;
    }
    let idx = points.partition_point(|&(ts, _)| ts < at);
    let (t0, p0) = points[idx - 1];
    let (t1, p1) = points[idx];
    if t1 <= t0 {
        p1
    } else {
        p0 + (p1 - p0) * (at - t0) as f64 / (t1 - t0) as f64
    }
}

/// Continuous trailing discharging samples within the last 4 hours
fn recent_discharging(samples: &[Sample], now_ts: i64) -> Vec<(i64, f64)> {
    let cutoff = now_ts - MAX_HISTORY_SECS;
    let mut recent: Vec<&Sample> = samples
        .iter()
        .filter(|s| s.ts >= cutoff && s.ts <= now_ts + 60 && s.pct.is_finite())
        .collect();
    recent.sort_by_key(|s| s.ts);
    let mut segment: Vec<(i64, f64)> = vec![];
    for s in recent {
        if s.charging {
            segment.clear();
            continue;
        }
        if let Some(&(prev_ts, _)) = segment.last()
            && s.ts - prev_ts > SEGMENT_GAP_SECS
        {
            segment.clear();
        }
        segment.push((s.ts, s.pct.clamp(0.0, 100.0)));
    }
    segment
}

fn power(supplies: &Path) -> Option<Power> {
    let mut all: Vec<PathBuf> = fs::read_dir(supplies)
        .ok()?
        .flatten()
        .map(|entry| entry.path())
        .collect();
    all.sort();
    let named = |starts: &'static [&str]| {
        all.iter().filter(move |path| {
            path.file_name()
                .and_then(|name| name.to_str())
                .is_some_and(|name| starts.iter().any(|start| name.starts_with(start)))
        })
    };
    let read = |path: &Path, name: &str| {
        fs::read_to_string(path.join(name))
            .ok()
            .map(|text| text.trim().to_string())
    };
    for path in named(&["BAT"]) {
        let Some(level) = read(path, "capacity").and_then(|text| text.parse::<u32>().ok()) else {
            continue;
        };
        let state = read(path, "status").unwrap_or_default();
        let icon = match state.as_str() {
            "Charging" => "battery-charging".into(),
            "Not charging" | "Full" => "plug".into(),
            _ => format!("battery-{}", (level / 10 * 10).clamp(10, 100)),
        };
        let text = if state.is_empty() {
            format!("{level}%")
        } else {
            format!("{level}% · {state}")
        };
        let mut pct = f64::from(level).clamp(0.0, 100.0);
        for (now_file, full_file) in [("energy_now", "energy_full"), ("charge_now", "charge_full")]
        {
            let now_val = read(path, now_file).and_then(|s| s.parse::<f64>().ok());
            let full_val = read(path, full_file).and_then(|s| s.parse::<f64>().ok());
            if let (Some(now_val), Some(full_val)) = (now_val, full_val)
                && full_val > 0.0
                && (now_val > 0.0 || level == 0)
            {
                let precise = (100.0 * now_val / full_val).clamp(0.0, 100.0);
                if (precise - pct).abs() <= 5.0 {
                    pct = precise;
                }
                break;
            }
        }
        return Some(Power {
            text,
            icon,
            discharging: state == "Discharging",
            level: Some(pct),
        });
    }
    named(&["AC", "ADP"])
        .any(|path| read(path, "online").as_deref() == Some("1"))
        .then(|| Power {
            text: "AC Power".into(),
            icon: "plug".into(),
            discharging: false,
            level: None,
        })
}

/// `80% · Discharging` and the icon for it. Without a battery it is the power supply
#[cfg(test)]
fn battery(supplies: &Path) -> Option<(String, String)> {
    power(supplies).map(|p| (p.text, p.icon))
}

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let mut page = Page::default();
    // No tiles before the mode is known: the shell would select the first one, and Enter would set a mode that nobody has
    // chosen. The window waits 40 ms for its rows, and the answer is mostly faster. It is only busy if not
    shell.view(View {
        busy: false,
        ..page.view()
    });
    job(&shell.events(), LATE, || {
        std::thread::sleep(Duration::from_millis(30))
    });
    let supplies = settings.power_supply.clone();
    let battery_state = settings.battery_state.clone();
    job(&shell.events(), BATTERY, move || {
        let found = power(&supplies);
        let state = found
            .as_ref()
            .filter(|p| p.discharging)
            .and(battery_state.as_deref())
            .map(state::read::<BatteryState>)
            .unwrap_or_default();
        (found, state)
    });
    let query = [settings.powermode.clone(), "query".into()];
    job(&shell.events(), QUERY, move || {
        run::run(&query, None, Duration::from_secs(2)).map(|output| {
            MODES
                .iter()
                .position(|(_, name, _)| *name == output.stdout.trim())
        })
    });

    let (mut tries, mut late) = (SLOW, false);
    for event in &events {
        match event {
            Event::Shell(FromShell::Pick(pick)) if page.running.is_none() => {
                let Some(mode) = MODES
                    .iter()
                    .position(|(mode, ..)| *mode == pick.id)
                    .filter(|_| page.asked.is_some())
                else {
                    continue;
                };
                page.running = Some(mode);
                tries += 1;
                let argv = [settings.powermode.clone(), MODES[mode].0.into()];
                job(&shell.events(), RUN, move || run::run(&argv, None, LIMIT));
                job(&shell.events(), tries, || std::thread::sleep(PATIENCE));
                shell.view(page.view());
                shell.set(page.rows());
            }
            Event::Shell(FromShell::Select(select)) => {
                let selected = MODES.iter().position(|(mode, ..)| *mode == select.id);
                if selected.is_some() && selected != page.selected && page.running.is_none() {
                    page.selected = selected;
                    if page.has_chart() {
                        shell.view(page.view());
                    }
                }
            }
            Event::Shell(FromShell::Closed(_)) if page.running.is_none() => return,
            // Busy only if the mode is late
            Event::Done(BATTERY, found) => {
                let (found, data) = take::<(Option<Power>, BatteryState)>(found);
                if let Some(p) = found {
                    page.battery = Some((p.text, p.icon));
                    page.discharging = p.discharging;
                    page.level = p.level.filter(|_| p.discharging);
                    if p.discharging {
                        page.history = recent_discharging(&data.samples, time::now());
                        page.modes = data.modes;
                    }
                }
                if page.asked.is_some() && page.discharging {
                    shell.set(page.rows());
                }
                shell.view(View {
                    busy: page.running.is_some() || late && page.asked.is_none(),
                    ..page.view()
                });
            }
            Event::Done(LATE, _) => {
                late = true;
                if page.asked.is_none() {
                    shell.view(page.view());
                }
            }
            Event::Done(QUERY, answer) => {
                page.asked = Some(take(answer));
                shell.view(View {
                    select: page.current().map(|mode| MODES[mode].0.into()),
                    ..page.view()
                });
                shell.set(page.rows());
            }
            Event::Done(RUN, ended) => {
                page.running = None;
                match take::<Result<run::Output, RunError>>(ended) {
                    Ok(_) => {
                        shell.close();
                    }
                    Err(_) if shell.is_closed() => notify::send(
                        &settings.common,
                        Notice {
                            title: FAILED,
                            icon: "nix-mascot-confused",
                            urgency: Urgency::Critical,
                            ..Default::default()
                        },
                    ),
                    Err(_) => {
                        shell.view(page.view());
                        shell.set(page.rows());
                        shell.error(FAILED);
                    }
                }
                if shell.is_closed() {
                    return;
                }
            }
            Event::Done(number, _) if number == tries && page.running.is_some() => {
                shell.close();
            }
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
        let put = |file: &str, text: &str| {
            let path = dir.join(file);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, text).unwrap()
        };
        let says =
            |text: &str, icon: &str| assert_eq!(battery(&dir), Some((text.into(), icon.into())));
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
        for (level, icon) in [
            ("19", "battery-10"),
            ("20", "battery-20"),
            ("99", "battery-90"),
            ("100", "battery-100"),
            ("104", "battery-100"),
        ] {
            put("BAT1/capacity", level);
            says(&format!("{level}% · Discharging"), icon);
        }
        for (state, icon) in [
            ("Charging", "battery-charging"),
            ("Not charging", "plug"),
            ("Full", "plug"),
        ] {
            put("BAT1/status", state);
            says(&format!("104% · {state}"), icon);
        }
    }
}
