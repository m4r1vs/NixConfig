//! Color temperature and brightness of the night light. The script `nightlight` does all the work, also its notifications.
//!
//! This menu searches its rows itself: a typed number is a value and never a row that has it, and the row for it says
//! what Enter will do
use crate::common::{notify, prelude::*, run};
use std::collections::VecDeque;

#[derive(Deserialize)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
    pub nightlight: String,
    /// Kelvin by day, the most that can be set
    pub day_temperature: u32,
}

/// What `nightlight` can be told
#[derive(Clone, Copy, Debug, PartialEq)]
enum Act { Auto, Off, Set(u32), Step(i32), Gamma(u32) }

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
    fn id(self) -> String { self.args().join(" ") }
    /// These can be pressed again and again. All others are a choice, which closes the window
    fn stays(self) -> bool { matches!(self, Act::Step(_) | Act::Gamma(_)) }
}

const ROWS: [(&str, &str, Act); 10] = [
    ("all-day", "Auto", Act::Auto), ("light-off", "Off", Act::Off), ("dusk", "Mild", Act::Set(5000)), ("evening", "Warm", Act::Set(4200)), ("night", "Night", Act::Set(3800)),
    ("candle", "Candle", Act::Set(2800)), ("brighter", "Warmer", Act::Step(-300)), ("darker", "Cooler", Act::Step(300)), ("dim", "Dim", Act::Gamma(85)), ("brighter", "Full", Act::Gamma(100)),
];
/// What `nightlight` keeps to
const COLDEST: u32 = 1500;
const PERCENT: (u32, u32) = (40, 100);

const STATUS: u64 = 0;
const RUN: u64 = 1;
/// It waits 3 s for hyprsunset by itself
const LIMIT: Duration = Duration::from_secs(15);
const FAILED: &str = "Night Light is not running";
const HELP: &str = "Type a preset, a temperature like 3400K or a brightness like 85%";

/// One line of `nightlight status`
#[derive(Clone, Debug, PartialEq)]
struct Status { mode: String, kelvin: u32, percent: u32, sun_kelvin: u32, elevation: String, phase: String }
impl Status {
    fn read(line: &str) -> Option<Self> {
        let [mode, kelvin, percent, sun_kelvin, _, elevation, phase] = line.split_whitespace().collect::<Vec<_>>().try_into().ok()?;
        Some(Self { mode: mode.into(), kelvin: kelvin.parse().ok()?, percent: percent.parse().ok()?, sun_kelvin: sun_kelvin.parse().ok()?, elevation: elevation.replace('-', "−"), phase: phase.into() })
    }
}

/// `85`, `85%`, `3400` or `3400 K`, within the limits, and its row. Up to 100 it can only be a brightness
fn value(text: &str, day: u32) -> Option<(Act, Row)> {
    let text = text.trim();
    let digits = text.trim_end_matches(['%', 'k', 'K']);
    let unit = &text[digits.len()..];
    let digits = digits.trim_end();
    if unit.len() > 1 || digits.is_empty() || !digits.bytes().all(|byte| byte.is_ascii_digit()) { return None }
    let typed = digits.parse().unwrap_or(u32::MAX);
    let percent = unit == "%" || unit.is_empty() && typed <= PERCENT.1;
    let n = if percent { typed.clamp(PERCENT.0, PERCENT.1) } else { typed.clamp(COLDEST, day) };
    let (act, icon, title) = if percent { (Act::Gamma(n), "dim", format!("Set brightness to {n}%")) } else { (Act::Set(n), "evening", format!("Set {n}K")) };
    // Why it is not the number that was typed
    let hint = match (typed.cmp(&n), percent) { (std::cmp::Ordering::Equal, _) => None, (std::cmp::Ordering::Less, _) => Some("The lowest".into()), (_, _) => Some("The highest".into()) };
    Some((act, Row { icon: Icon::name(icon), hint, ..Row::new("value", title) }))
}

struct Page {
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
            id: "main".into(), columns: self.columns(), input: Input::Query, sort: Sort::None, placeholder: Some("Preset, Kelvin or %…".into()), icon: Icon::name("evening"),
            status, busy: self.asking || self.running.is_some(),
            // Without it the shell sends no Enter while there is no row. After a text without any, that is until the
            // rows for the next one are there, and Enter can be faster. It says something, unlike other menus where nothing
            // matches, as the text may have been meant as a value
            other: Some(Other::new("none", HELP, When::Nomatch)), ..Default::default()
        }
    }
    /// The row of a value has the whole line
    fn columns(&self) -> u8 { if value(&self.typed, self.day).is_some() { 1 } else { 2 } }
    fn row(&self, (icon, title, act): (&str, &str, Act)) -> Row {
        let hint = match act {
            Act::Auto => self.status.as_ref().map(|s| format!("{}K", s.sun_kelvin)),
            Act::Off => Some(format!("{}K", self.day)),
            Act::Set(kelvin) => Some(format!("{kelvin}K")),
            Act::Step(by) => Some(format!("{}{}K", if by < 0 { "−" } else { "+" }, by.abs())),
            Act::Gamma(percent) => Some(format!("{percent}%")),
        };
        let current = self.status.as_ref().is_some_and(|s| match act { Act::Auto => s.mode == "auto", Act::Off => s.mode == "off", Act::Set(kelvin) => s.mode == "manual" && s.kelvin == kelvin, _ => false });
        Row { icon: Icon::name(icon), hint, state: if current { vec![State::Active] } else if act.stays() { vec![State::Quiet] } else { vec![] }, ..Row::new(act.id(), title) }
    }
    /// Those with the text in their title, the ones that begin with it first
    fn found(text: &str) -> Vec<(&'static str, &'static str, Act)> {
        let text = text.trim().to_lowercase();
        let mut rows: Vec<_> = ROWS.into_iter().filter(|(_, title, _)| title.to_lowercase().contains(&text)).collect();
        rows.sort_by_key(|(_, title, _)| !title.to_lowercase().starts_with(&text));
        rows
    }
    fn rows(&self) -> Vec<Row> {
        match value(&self.typed, self.day) { Some((_, row)) => vec![row], None => Self::found(&self.typed).into_iter().map(|row| self.row(row)).collect() }
    }
    /// Whether the window closes when it is done, too
    fn picked(&self, pick: &Pick) -> Option<(Act, bool)> {
        if let Some((act, _)) = value(&pick.query, self.day) { return Some((act, true)) }
        let found = Self::found(&pick.query);
        // Enter can be faster than the answer to the last key. The selected row is one of an older text then, and the
        // best one for this text is what the user would have seen
        let chosen = found.iter().find(|(_, _, act)| self.typed == pick.query && act.id() == pick.id).or(found.first())?;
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
    let mut page = Page { day: settings.day_temperature, status: None, asking: true, typed: String::new(), running: None, waiting: VecDeque::new() };
    let ask = || {
        let argv = [settings.nightlight.clone(), "status".into()];
        job(&shell.events(), STATUS, move || run::run(&argv, None, LIMIT).ok().and_then(|output| Status::read(&output.stdout)));
    };
    let start = |page: &mut Page| if let Some(act) = page.waiting.pop_front() {
        page.running = Some(act);
        let argv = run::argv(std::slice::from_ref(&settings.nightlight), act.args());
        job(&shell.events(), RUN, move || run::run(&argv, None, LIMIT).map(drop));
    };
    // The rows open the window, so it is not empty for a moment. Busy comes after them
    shell.view(View { busy: false, ..page.view() });
    shell.rows(page.rows());
    shell.view(page.view());
    ask();

    // `is_closed` is known before the last Enter was read
    let (mut closing, mut closed) = (false, false);
    for event in &events {
        match event {
            Event::Shell(FromShell::Query(typed)) => {
                let before = page.columns();
                page.typed = typed.text;
                shell.set(page.rows());
                if page.columns() != before { shell.view(page.view()); }
            }
            Event::Shell(FromShell::Pick(pick)) if !closing => {
                let Some((act, close)) = page.picked(&pick) else { continue };
                closing = close;
                page.push(act);
                if page.running.is_none() { start(&mut page); shell.view(page.view()); }
            }
            Event::Shell(FromShell::Closed(_)) => {
                closed = true;
                if page.running.is_none() { return }
            }
            // Another one comes after what is running
            Event::Done(STATUS, found) if page.running.is_none() => {
                page.asking = false;
                page.status = take(found);
                shell.view(page.view());
                for row in ROWS.map(|row| page.row(row)) { shell.update(Update { id: row.id, hint: row.hint, state: Some(row.state), ..Default::default() }); }
                if page.status.is_none() { shell.error(FAILED); }
            }
            Event::Done(RUN, ended) => {
                page.running = None;
                if take::<Result<(), RunError>>(ended).is_err() {
                    page.waiting.clear();
                    (page.asking, closing) = (false, false);
                    if shell.is_closed() {
                        notify::send(&settings.common, Notice { title: FAILED, icon: "nix-mascot-confused", urgency: Urgency::Critical, ..Default::default() });
                        return;
                    }
                    shell.view(page.view());
                    shell.error(FAILED);
                    continue;
                }
                start(&mut page);
                if page.running.is_some() { continue }
                if closed { return }
                if closing { shell.close(); } else { ask() }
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
        let says = |text: &str| value(text, 6500).map(|(act, row)| (act.id(), row.title, row.hint.unwrap_or_default()));
        let is = |id: &str, title: &str, hint: &str| Some((id.into(), title.into(), hint.into()));
        for text in ["85", "85%", " 85 % ", "085"] { assert_eq!(says(text), is("gamma 85", "Set brightness to 85%", ""), "{text}") }
        for text in ["3400", "3400K", "3400k", "3400 K "] { assert_eq!(says(text), is("set 3400", "Set 3400K", ""), "{text}") }
        assert_eq!(says("100"), is("gamma 100", "Set brightness to 100%", ""));
        assert_eq!(says("101"), is("set 1500", "Set 1500K", "The lowest"));
        assert_eq!(says("0"), is("gamma 40", "Set brightness to 40%", "The lowest"));
        assert_eq!(says("300%"), is("gamma 100", "Set brightness to 100%", "The highest"));
        assert_eq!(says("85K"), is("set 1500", "Set 1500K", "The lowest"));
        assert_eq!(says("99999999999999"), is("set 6500", "Set 6500K", "The highest"));
        for text in ["", " ", "%", "K", "-300", "+300", "3.5", "85%%", "3400KK", "85 %K", "warm", "3400 warm", "٣"] { assert_eq!(says(text), None, "{text}") }
    }

    #[test]
    fn those_that_begin_with_the_text_come_first() {
        let titles = |text: &str| Page::found(text).iter().map(|(_, title, _)| *title).collect::<Vec<_>>();
        assert_eq!(titles("").len(), 10);
        assert_eq!(titles("o"), ["Off", "Auto", "Cooler"]);
        assert_eq!(titles(" WARM "), ["Warm", "Warmer"]);
        assert!(titles("300").is_empty() && titles("x").is_empty());
    }

    #[test]
    fn a_line_of_status() {
        let status = Status::read("manual 4200 85 3800 100 -12.4 Night\n").unwrap();
        assert_eq!((status.kelvin, status.percent, status.sun_kelvin, status.elevation.as_str(), status.phase.as_str()), (4200, 85, 3800, "−12.4", "Night"));
        for line in ["", "auto", "auto a b c d e f", "manual 1 2 3 4 5 6 7"] { assert_eq!(Status::read(line), None) }
    }
}
