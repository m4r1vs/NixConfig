//! Color temperature and brightness of the night light. The script `nightlight` does all the work, also its notifications.
//!
//! This menu searches its rows itself: a typed number is a value and never a row that has it, and the row for it says
//! what Enter will do. Moving across rows previews the color temperature on the monitor via `nightlight try`, and the
//! day's solar curve is shown above the rows.
use crate::common::{notify, prelude::*, run, time};
use std::collections::VecDeque;

#[derive(Deserialize)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
    pub nightlight: String,
    /// Kelvin by day, the most that can be set
    pub day_temperature: u32,
}

/// `nightlight curve`: sunrise and sunset in minutes, and what Auto sets every 15 minutes from midnight on
struct Curve {
    rise: i64,
    set: i64,
    kelvin: Vec<u32>,
}
impl Curve {
    fn read(line: &str) -> Option<Self> {
        let mut all = line.split_whitespace().map(|n| n.parse::<u32>().ok());
        let (rise, set) = (all.next()??, all.next()??);
        Some(Self {
            rise: rise.into(),
            set: set.into(),
            kelvin: all.collect::<Option<Vec<_>>>().filter(|k| k.len() == 96)?,
        })
    }
    /// At a minute of the day, also of the next one
    fn at(&self, minute: i64) -> f64 {
        let (i, part) = (
            minute.rem_euclid(1440) as usize / 15,
            (minute.rem_euclid(15)) as f64 / 15.0,
        );
        let (a, b) = (
            f64::from(self.kelvin[i]),
            f64::from(self.kelvin[(i + 1) % 96]),
        );
        a + (b - a) * part
    }
}

/// Minutes of the line before and after now, and between two of its points
const PAST: i64 = 6 * 60;
const NEXT: i64 = 18 * 60;
const STEP: i64 = 10;
/// The kelvin at the bottom of the line
const GROUND: f64 = 1800.0;

/// What `nightlight` can be told
#[derive(Clone, Copy, Debug, PartialEq)]
enum Act {
    Auto,
    Off,
    Set(u32),
    Step(i32),
    Gamma(u32),
}

impl Act {
    fn args(self) -> Vec<String> {
        match self {
            Act::Auto => vec!["auto".into()],
            Act::Off => vec!["off".into()],
            Act::Set(kelvin) => vec!["set".into(), kelvin.to_string()],
            Act::Step(by) => vec!["step".into(), by.to_string()],
            Act::Gamma(percent) => vec!["gamma".into(), percent.to_string()],
        }
    }
    /// The same as the id of its row
    fn id(self) -> String {
        self.args().join(" ")
    }
    /// These can be pressed again and again. All others are a choice, which closes the window
    fn stays(self) -> bool {
        matches!(self, Act::Step(_) | Act::Gamma(_))
    }
}

const ROWS: [(&str, &str, Act); 10] = [
    ("all-day", "Auto", Act::Auto),
    ("light-off", "Off", Act::Off),
    ("dusk", "Mild", Act::Set(5000)),
    ("evening", "Warm", Act::Set(4200)),
    ("night", "Night", Act::Set(3800)),
    ("candle", "Candle", Act::Set(2800)),
    ("brighter", "Warmer", Act::Step(-300)),
    ("darker", "Cooler", Act::Step(300)),
    ("dim", "Dim", Act::Gamma(85)),
    ("brighter", "Full", Act::Gamma(100)),
];
/// What `nightlight` keeps to
const COLDEST: u32 = 1500;
const PERCENT: (u32, u32) = (40, 100);

const STATUS: u64 = 0;
const RUN: u64 = 1;
const CURVE: u64 = 2;
/// It waits 3 s for hyprsunset by itself
const LIMIT: Duration = Duration::from_secs(15);
const FAILED: &str = "Night Light is not running";
const HELP: &str = "Type a preset, a temperature like 3400K or a brightness like 85%";

/// One line of `nightlight status`
#[derive(Clone, Debug, PartialEq)]
struct Status {
    mode: String,
    kelvin: u32,
    percent: u32,
    sun_kelvin: u32,
    sun_percent: u32,
    elevation: String,
    phase: String,
}
impl Status {
    fn read(line: &str) -> Option<Self> {
        let [
            mode,
            kelvin,
            percent,
            sun_kelvin,
            sun_percent,
            elevation,
            phase,
        ] = line
            .split_whitespace()
            .collect::<Vec<_>>()
            .try_into()
            .ok()?;
        Some(Self {
            mode: mode.into(),
            kelvin: kelvin.parse().ok()?,
            percent: percent.parse().ok()?,
            sun_kelvin: sun_kelvin.parse().ok()?,
            sun_percent: sun_percent.parse().ok()?,
            elevation: elevation.replace('-', "−"),
            phase: phase.into(),
        })
    }
}

/// `85`, `85%`, `3400` or `3400 K`, within the limits, and its row. Up to 100 it can only be a brightness
fn value(text: &str, day: u32) -> Option<(Act, Row)> {
    let text = text.trim();
    let digits = text.trim_end_matches(['%', 'k', 'K']);
    let unit = &text[digits.len()..];
    let digits = digits.trim_end();
    if unit.len() > 1 || digits.is_empty() || !digits.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    let typed = digits.parse().unwrap_or(u32::MAX);
    let percent = unit == "%" || unit.is_empty() && typed <= PERCENT.1;
    let n = if percent {
        typed.clamp(PERCENT.0, PERCENT.1)
    } else {
        typed.clamp(COLDEST, day)
    };
    let (act, icon, title) = if percent {
        (Act::Gamma(n), "dim", format!("Set brightness to {n}%"))
    } else {
        (Act::Set(n), "evening", format!("Set {n}K"))
    };
    // Why it is not the number that was typed
    let hint = match (typed.cmp(&n), percent) {
        (std::cmp::Ordering::Equal, _) => None,
        (std::cmp::Ordering::Less, _) => Some("The lowest".into()),
        (_, _) => Some("The highest".into()),
    };
    Some((
        act,
        Row {
            icon: Icon::name(icon),
            hint,
            ..Row::new("value", title)
        },
    ))
}

/// Owns the live-preview worker (`Latest`) and guarantees `nightlight sync` restores the monitor
/// whenever a `try` preview was shown without a kept `Pick` — even on early return or panic.
struct RestoreGuard {
    program: String,
    tries: Option<Latest<Vec<String>>>,
    dirty: bool,
}

impl RestoreGuard {
    fn new(program: String) -> Self {
        Self {
            tries: Some(Self::worker(&program)),
            program,
            dirty: false,
        }
    }

    fn worker(program: &str) -> Latest<Vec<String>> {
        let cmd = program.to_string();
        Latest::new(move |args: Vec<String>| {
            let _ = run::run(&run::argv(std::slice::from_ref(&cmd), args), None, LIMIT);
        })
    }

    fn preview(&mut self, kelvin: u32, percent: u32) {
        self.dirty = true;
        if let Some(tries) = &self.tries {
            tries.push(vec!["try".into(), kelvin.to_string(), percent.to_string()]);
        }
    }

    fn kept(&mut self, closing: bool) {
        let was_dirty = std::mem::take(&mut self.dirty);
        if closing {
            // Join any in-flight `try` so it can never overwrite the committed choice
            self.tries.take();
        } else if was_dirty {
            // Drain any in-flight `try` before `step`/`gamma`, then keep previewing active
            self.tries.take();
            self.tries = Some(Self::worker(&self.program));
        }
    }

    /// Drains any in-flight `try` and synchronously runs `nightlight sync` if an unkept preview ran.
    fn restore(&mut self) {
        self.tries.take();
        if std::mem::take(&mut self.dirty) {
            let argv = [self.program.clone(), "sync".into()];
            let _ = run::run(&argv, None, LIMIT);
        }
    }
}

impl Drop for RestoreGuard {
    fn drop(&mut self) {
        self.restore();
    }
}

struct Page {
    curve: Option<Curve>,
    selected: Option<String>,
    day: u32,
    status: Option<Status>,
    /// The first answer is still missing
    asking: bool,
    /// The text that the rows in the window belong to
    typed: String,
    running: Option<Act>,
    waiting: VecDeque<Act>,
}

impl Page {
    fn view(&self) -> View {
        let status = self.status.as_ref().map(|s| match s.mode.as_str() {
            "auto" => format!("Auto · {}K · {}, Sun {}°", s.kelvin, s.phase, s.elevation),
            "off" => format!("Off · {}K", self.day),
            "manual" => format!("Manual · {}K · {}%", s.kelvin, s.percent),
            _ => format!("{}K", s.kelvin),
        });
        View {
            id: "main".into(),
            columns: self.columns(),
            input: Input::Query,
            sort: Sort::None,
            placeholder: Some("Preset, Kelvin or %…".into()),
            icon: Icon::name("evening"),
            status,
            busy: self.asking || self.running.is_some(),
            follow: true,
            body: self.body().or(self.nothing_yet()),
            // Without it the shell sends no Enter while there is no row. After a text without any, that is until the
            // rows for the next one are there, and Enter can be faster. It says something, unlike other menus where nothing
            // matches, as the text may have been meant as a value
            other: Some(Other::new("none", HELP, When::Nomatch)),
            ..Default::default()
        }
    }

    /// Row ID matching the currently active mode/preset, if any
    fn active_id(&self) -> Option<String> {
        let s = self.status.as_ref()?;
        ROWS.iter()
            .find(|(_, _, act)| match act {
                Act::Auto => s.mode == "auto",
                Act::Off => s.mode == "off",
                Act::Set(kelvin) => s.mode == "manual" && s.kelvin == *kelvin,
                _ => false,
            })
            .map(|(_, _, act)| act.id())
    }

    /// What the selected row, or the typed value, would do
    fn act(&self) -> Option<Act> {
        if let Some((act, _)) = value(&self.typed, self.day) {
            return Some(act);
        }
        let id = self.selected.as_ref()?;
        ROWS.into_iter()
            .map(|(_, _, act)| act)
            .find(|act| act.id() == *id)
    }

    /// The kelvin and percent of the monitor with that
    fn result(&self, act: Act) -> Option<(u32, u32)> {
        let now = self.status.as_ref()?;
        Some(match act {
            Act::Auto => (now.sun_kelvin, now.sun_percent),
            Act::Off => (self.day, 100),
            Act::Set(kelvin) => (kelvin, now.percent),
            Act::Step(by) => (
                now.kelvin
                    .saturating_add_signed(by)
                    .clamp(COLDEST, self.day),
                now.percent,
            ),
            Act::Gamma(percent) => (now.kelvin, percent),
        })
    }

    /// The next 18 hours: with Auto the sun decides, and everything else stays as it is
    fn body(&self) -> Option<Body> {
        let (curve, act) = (self.curve.as_ref()?, self.act()?);
        let ((kelvin, percent), status) = (self.result(act)?, self.status.as_ref()?);
        if status.mode.is_empty() {
            return None;
        }
        let now = time::now();
        let start = time::of_day(now);
        let sun = act == Act::Auto;
        let span = (f64::from(self.day) - GROUND).max(1.0);
        let height = |k: f64| ((k - GROUND) / span).clamp(0.0, 1.0);
        let line = (-PAST / STEP..=NEXT / STEP)
            .map(|i| i * STEP)
            .map(|t| {
                height(if t < 0 || sun {
                    curve.at(start + t)
                } else {
                    kelvin.into()
                })
            })
            .collect();
        let place = |minute: i64| (minute + PAST) as f64 / (PAST + NEXT) as f64;
        let mut marks = Vec::with_capacity(2);
        for (what, at) in [("Sunrise", curve.rise), ("Sunset", curve.set)] {
            let at = (at - start + PAST).rem_euclid(1440);
            marks.push(ChartMark {
                at: place(at - PAST),
                text: format!("{what} {}", time::clock(now + (at - PAST) * 60)),
                strong: false,
            });
        }
        let name = ROWS
            .iter()
            .find(|(_, _, a)| *a == act)
            .map_or("Manual", |(_, name, _)| name);
        Some(Body {
            caption: Some(if sun {
                format!("{name} · follows the sun")
            } else {
                format!("{name} · until you change it")
            }),
            text: Some(if percent < 100 && !sun {
                format!("{kelvin}K · {percent}%")
            } else {
                format!("{kelvin}K")
            }),
            size: Size::Large,
            chart: Some(Chart {
                line,
                now: place(0),
                marks,
            }),
            detail: None,
            ..Default::default()
        })
    }

    /// As high as what comes, so that no row moves then
    fn nothing_yet(&self) -> Option<Body> {
        self.asking.then(|| Body {
            caption: Some("Night Light".into()),
            text: Some("…".into()),
            size: Size::Large,
            chart: Some(Chart::default()),
            ..Default::default()
        })
    }

    /// The row of a value has the whole line
    fn columns(&self) -> u8 {
        if value(&self.typed, self.day).is_some() {
            1
        } else {
            2
        }
    }
    fn row(&self, (icon, title, act): (&str, &str, Act)) -> Row {
        let hint = match act {
            Act::Auto => self.status.as_ref().map(|s| format!("{}K", s.sun_kelvin)),
            Act::Off => Some(format!("{}K", self.day)),
            Act::Set(kelvin) => Some(format!("{kelvin}K")),
            Act::Step(by) => Some(format!("{}{}K", if by < 0 { "−" } else { "+" }, by.abs())),
            Act::Gamma(percent) => Some(format!("{percent}%")),
        };
        let current = self.status.as_ref().is_some_and(|s| match act {
            Act::Auto => s.mode == "auto",
            Act::Off => s.mode == "off",
            Act::Set(kelvin) => s.mode == "manual" && s.kelvin == kelvin,
            _ => false,
        });
        Row {
            icon: Icon::name(icon),
            hint,
            state: if current {
                vec![State::Active]
            } else if act.stays() {
                vec![State::Quiet]
            } else {
                vec![]
            },
            ..Row::new(act.id(), title)
        }
    }
    /// Those with the text in their title, the ones that begin with it first
    fn found(text: &str) -> Vec<(&'static str, &'static str, Act)> {
        let text = text.trim().to_lowercase();
        let mut rows: Vec<_> = ROWS
            .into_iter()
            .filter(|(_, title, _)| title.to_lowercase().contains(&text))
            .collect();
        rows.sort_by_key(|(_, title, _)| !title.to_lowercase().starts_with(&text));
        rows
    }
    fn rows(&self) -> Vec<Row> {
        match value(&self.typed, self.day) {
            Some((_, row)) => vec![row],
            None => Self::found(&self.typed)
                .into_iter()
                .map(|row| self.row(row))
                .collect(),
        }
    }
    /// Whether the window closes when it is done, too
    fn picked(&self, pick: &Pick) -> Option<(Act, bool)> {
        if let Some((act, _)) = value(&pick.query, self.day) {
            return Some((act, true));
        }
        let found = Self::found(&pick.query);
        // Enter can be faster than the answer to the last key. The selected row is one of an older text then, and the
        // best one for this text is what the user would have seen
        let chosen = found
            .iter()
            .find(|(_, _, act)| self.typed == pick.query && act.id() == pick.id)
            .or(found.first())?;
        Some((chosen.2, !chosen.2.stays()))
    }
    /// One after another, and those that wait as one if that is the same
    fn push(&mut self, act: Act) {
        match (self.waiting.back_mut(), act) {
            (Some(Act::Step(by)), Act::Step(more)) => *by += more,
            (Some(last @ Act::Gamma(_)), Act::Gamma(_)) => *last = act,
            _ => self.waiting.push_back(act),
        }
    }
}

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let mut page = Page {
        curve: None,
        selected: None,
        day: settings.day_temperature,
        status: None,
        asking: true,
        typed: String::new(),
        running: None,
        waiting: VecDeque::new(),
    };
    let ask = || {
        let argv = [settings.nightlight.clone(), "status".into()];
        job(&shell.events(), STATUS, move || {
            run::run(&argv, None, LIMIT)
                .ok()
                .and_then(|output| Status::read(&output.stdout))
        });
    };
    let curve_argv = [settings.nightlight.clone(), "curve".into()];
    job(&shell.events(), CURVE, move || {
        run::run(&curve_argv, None, LIMIT)
            .ok()
            .and_then(|output| Curve::read(&output.stdout))
    });
    let mut restore = RestoreGuard::new(settings.nightlight.clone());
    let start = |page: &mut Page| {
        if let Some(act) = page.waiting.pop_front() {
            page.running = Some(act);
            let argv = run::argv(std::slice::from_ref(&settings.nightlight), act.args());
            job(&shell.events(), RUN, move || {
                run::run(&argv, None, LIMIT).map(drop)
            });
        }
    };
    // The rows open the window, so it is not empty for a moment. Busy comes after them
    shell.view(View {
        busy: false,
        ..page.view()
    });
    shell.rows(page.rows());
    shell.view(page.view());
    ask();

    // `is_closed` is known before the last Enter was read
    let (mut closing, mut closed) = (false, false);
    let (mut initial_select, mut ignore_select) = (true, None::<String>);
    let mut tried = None::<(u32, u32)>;
    for event in &events {
        match event {
            Event::Shell(FromShell::Query(typed)) => {
                if !typed.text.is_empty() {
                    initial_select = false;
                }
                page.typed = typed.text;
                shell.set(page.rows());
                shell.view(page.view());
            }
            Event::Shell(FromShell::Select(select)) => {
                let begins = page.selected.is_none();
                let programmatic = ignore_select.take().as_deref() == Some(select.id.as_str());
                // The row of a typed value is none of these, and says itself what it does
                page.selected = Some(select.id);
                if !begins && !programmatic {
                    initial_select = false;
                }
                shell.view(page.view());
                // What is there when the menu opens is no choice yet. Nor is a value of which more digits will come
                let choice = page
                    .act()
                    .filter(|_| {
                        !begins
                            && !programmatic
                            && !closing
                            && value(&page.typed, page.day).is_none()
                    })
                    .and_then(|act| page.result(act));
                if let Some((kelvin, percent)) = choice
                    && tried != choice
                {
                    tried = choice;
                    restore.preview(kelvin, percent);
                }
            }
            Event::Done(CURVE, found) => {
                page.curve = take(found);
                shell.view(page.view());
            }
            Event::Shell(FromShell::Pick(pick)) if !closing => {
                let Some((act, close)) = page.picked(&pick) else {
                    continue;
                };
                initial_select = false;
                tried = None;
                restore.kept(close);
                closing = close;
                page.push(act);
                if page.running.is_none() {
                    start(&mut page);
                    shell.view(page.view());
                }
            }
            Event::Shell(FromShell::Closed(_)) => {
                closed = true;
                restore.restore();
                if page.running.is_none() {
                    return;
                }
            }
            // Another one comes after what is running
            Event::Done(STATUS, found) if page.running.is_none() => {
                page.asking = false;
                page.status = take(found);
                let select = if initial_select && page.typed.is_empty() {
                    initial_select = false;
                    let active = page.active_id();
                    if let Some(id) = &active {
                        if page.selected.as_deref() != Some(id.as_str()) {
                            ignore_select = Some(id.clone());
                        }
                        page.selected = Some(id.clone());
                    }
                    active
                } else {
                    None
                };
                shell.view(View {
                    select,
                    ..page.view()
                });
                for row in ROWS.map(|row| page.row(row)) {
                    shell.update(Update {
                        id: row.id,
                        hint: row.hint,
                        state: Some(row.state),
                        ..Default::default()
                    });
                }
                if page.status.is_none() {
                    shell.error(FAILED);
                }
            }
            Event::Done(RUN, ended) => {
                page.running = None;
                if take::<Result<(), RunError>>(ended).is_err() {
                    page.waiting.clear();
                    (page.asking, closing) = (false, false);
                    if shell.is_closed() {
                        notify::send(
                            &settings.common,
                            Notice {
                                title: FAILED,
                                icon: "nix-mascot-confused",
                                urgency: Urgency::Critical,
                                ..Default::default()
                            },
                        );
                        return;
                    }
                    shell.view(page.view());
                    shell.error(FAILED);
                    continue;
                }
                start(&mut page);
                if page.running.is_some() {
                    continue;
                }
                if closed {
                    return;
                }
                if closing {
                    shell.close();
                } else {
                    ask()
                }
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_typed_value() {
        let says = |text: &str| {
            value(text, 6500).map(|(act, row)| (act.id(), row.title, row.hint.unwrap_or_default()))
        };
        let is = |id: &str, title: &str, hint: &str| Some((id.into(), title.into(), hint.into()));
        for text in ["85", "85%", " 85 % ", "085"] {
            assert_eq!(
                says(text),
                is("gamma 85", "Set brightness to 85%", ""),
                "{text}"
            )
        }
        for text in ["3400", "3400K", "3400k", "3400 K "] {
            assert_eq!(says(text), is("set 3400", "Set 3400K", ""), "{text}")
        }
        assert_eq!(says("100"), is("gamma 100", "Set brightness to 100%", ""));
        assert_eq!(says("101"), is("set 1500", "Set 1500K", "The lowest"));
        assert_eq!(
            says("0"),
            is("gamma 40", "Set brightness to 40%", "The lowest")
        );
        assert_eq!(
            says("300%"),
            is("gamma 100", "Set brightness to 100%", "The highest")
        );
        assert_eq!(says("85K"), is("set 1500", "Set 1500K", "The lowest"));
        assert_eq!(
            says("99999999999999"),
            is("set 6500", "Set 6500K", "The highest")
        );
        for text in [
            "",
            " ",
            "%",
            "K",
            "-300",
            "+300",
            "3.5",
            "85%%",
            "3400KK",
            "85 %K",
            "warm",
            "3400 warm",
            "٣",
        ] {
            assert_eq!(says(text), None, "{text}")
        }
    }

    #[test]
    fn those_that_begin_with_the_text_come_first() {
        let titles = |text: &str| {
            Page::found(text)
                .iter()
                .map(|(_, title, _)| *title)
                .collect::<Vec<_>>()
        };
        assert_eq!(titles("").len(), 10);
        assert_eq!(titles("o"), ["Off", "Auto", "Cooler"]);
        assert_eq!(titles(" WARM "), ["Warm", "Warmer"]);
        assert!(titles("300").is_empty() && titles("x").is_empty());
    }

    #[test]
    fn a_line_of_status() {
        let status = Status::read("manual 4200 85 3800 100 -12.4 Night\n").unwrap();
        assert_eq!(
            (
                status.kelvin,
                status.percent,
                status.sun_kelvin,
                status.sun_percent,
                status.elevation.as_str(),
                status.phase.as_str()
            ),
            (4200, 85, 3800, 100, "−12.4", "Night")
        );
        for line in ["", "auto", "auto a b c d e f", "manual 1 2 3 4 5 6 7"] {
            assert_eq!(Status::read(line), None)
        }
    }

    #[test]
    fn a_line_of_curve() {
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
        let curve = Curve::read(&format!("420 1140 {kelvins}\n")).unwrap();
        assert_eq!((curve.rise, curve.set, curve.kelvin.len()), (420, 1140, 96));
        assert_eq!(curve.at(0), 3800.0);
        assert_eq!(curve.at(12 * 60), 6000.0);
        assert!(Curve::read("420 1140 3800").is_none());
    }
}
