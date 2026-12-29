//! Wallpapers, to try and to set. The window stays open, so several can be tried.
//!
//! Setting one has two halves of `custom-wallpaper-theme`: the picture, which is there at once, and all the colors that
//! come from it, which take a while. Whoever tries the next one does not wait for the colors of the last
use crate::common::{prelude::*, run};
use std::{collections::{HashSet, VecDeque}, env, fs, os::unix::fs::{MetadataExt, symlink}, path::{Path, PathBuf}, sync::{Arc, Mutex, atomic::{AtomicU32, Ordering}}, time::SystemTime};

#[derive(Deserialize)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
    pub directory: PathBuf,
    /// The link to the current one
    pub current: PathBuf,
    /// These get the name of a file in the directory. The first one sets the picture, the second one the colors
    pub set: Vec<String>,
    pub theme: Vec<String>,
    pub magick: String,
}

const KINDS: [&str; 6] = ["jpg", "jpeg", "png", "webp", "gif", "heic"];
/// Twice what a tile is wide and high, for displays with a scale
const SIZE: (u32, u32) = (688, 388);
/// Small pictures that are made at the same time
const WORKERS: usize = 4;

const SMALL: u64 = 0;
const SET: u64 = 1;
const THEME: u64 = 2;
const LIMIT: Duration = Duration::from_secs(60);

/// The longest name of a file, in bytes
const NAME_MAX: usize = 255;
/// Of the current one. Its color can be nearly that of the selected one, as both come from the wallpaper. So it has a pin, too
const CURRENT: [State; 2] = [State::Active, State::Pinned];

struct Wallpaper { name: String, extension: String, small: PathBuf }

/// All pictures of the directory, by name. `cache` is where the small ones are, with the time of the original in their
/// name, so one that was changed gets a new one
fn wallpapers(directory: &Path, cache: &Path) -> Vec<Wallpaper> {
    let mut all: Vec<Wallpaper> = fs::read_dir(directory).into_iter().flatten().flatten().filter_map(|entry| {
        let name = entry.file_name().to_str().filter(|name| !name.starts_with('.'))?.to_string();
        let extension = name.rsplit_once('.')?.1.to_lowercase();
        // Of what a link leads to
        let file = fs::metadata(entry.path()).ok().filter(|file| file.is_file() && KINDS.contains(&extension.as_str()))?;
        let small = cache.join(small_name(&name, file.mtime()));
        Some(Wallpaper { name, extension, small })
    }).collect();
    all.sort_by_cached_key(|wallpaper| (wallpaper.name.to_lowercase(), wallpaper.name.clone()));
    all
}

/// Of the small picture. If that is too long, the end is a hash of all of it
fn small_name(name: &str, changed: i64) -> String {
    let end = format!("-{changed}.jpg");
    if name.len() + end.len() <= NAME_MAX { return format!("{name}{end}") }
    // FNV-1a, as that of the standard library may be another one tomorrow
    let hash = name.bytes().fold(0xcbf2_9ce4_8422_2325_u64, |hash, byte| (hash ^ u64::from(byte)).wrapping_mul(0x100_0000_01b3));
    let end = format!("-{hash:016x}{end}");
    format!("{}{end}", &name[..name.floor_char_boundary(NAME_MAX - end.len())])
}

/// `New_York_Subway.jpg` is `New York Subway`
fn title(name: &str) -> String { name.rsplit_once('.').map_or(name, |(name, _)| name).replace(['_', '-'], " ") }

fn ready(small: &Path) -> bool { fs::metadata(small).is_ok_and(|file| file.len() > 0) }

/// Never a half one in its place, also if two windows make the same
fn shrink(magick: &str, original: &Path, extension: &str, small: &Path) -> Result<(), RunError> {
    static NEXT: AtomicU32 = AtomicU32::new(0);
    let hidden = small.with_file_name(format!(".{}-{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed)));
    // `%d`, `[1]` and `*` in a name mean something to ImageMagick, so it gets a link with a plain one
    let (link, new) = (hidden.with_extension(extension), hidden.with_extension("new"));
    let _ = fs::remove_file(&link);
    symlink(original, &link)?;
    let (width, height) = SIZE;
    let made = run::run(&[
        magick, "-limit", "thread", "2", "-quiet", "-define", &format!("jpeg:size={}x{}", width * 2, height * 2),
        // Only the first picture of a GIF
        &format!("{}[0]", link.display()), "-auto-orient", "-thumbnail", &format!("{width}x{height}^"), "-gravity", "center", "-background", "black", "-extent", &format!("{width}x{height}"),
        "-quality", "85", &format!("jpg:{}", new.display()),
    ], None, Duration::from_secs(30));
    let _ = fs::remove_file(link);
    let made = made.and_then(|_| if ready(&new) { Ok(fs::rename(&new, small)?) } else { Err(RunError::Missing) });
    if made.is_err() { let _ = fs::remove_file(new); }
    made
}

/// Small pictures of files that are gone or changed. What another window may still work on stays for an hour
fn clean(cache: &Path, wanted: &HashSet<PathBuf>) {
    for file in fs::read_dir(cache).into_iter().flatten().flatten() {
        let new = || file.metadata().and_then(|file| file.modified()).is_ok_and(|time| SystemTime::now().duration_since(time).is_ok_and(|age| age < Duration::from_secs(3600)));
        if !wanted.contains(&file.path()) && !(file.file_name().as_encoded_bytes().starts_with(b".") && new()) { let _ = fs::remove_file(file.path()); }
    }
}

/// A command that gets one name after another, and only the last one of those that came while it was running
struct Line { id: u64, command: Vec<String>, running: Option<String>, next: Option<String> }
impl Line {
    fn new(id: u64, command: &[String]) -> Self { Self { id, command: command.to_vec(), running: None, next: None } }
    fn push(&mut self, shell: &Shell, name: String) {
        if self.running.is_some() { self.next = Some(name); return }
        let argv = run::argv(&self.command, [&name]);
        self.running = Some(name);
        job(&shell.events(), self.id, move || run::run(&argv, None, LIMIT).map(drop));
    }
    /// It is through with this one. Goes on with the next
    fn ended(&mut self, shell: &Shell) -> String {
        let name = self.running.take().unwrap_or_default();
        if let Some(next) = self.next.take() { self.push(shell, next) }
        name
    }
    fn idle(&self) -> bool { self.running.is_none() }
}

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let _ = fs::create_dir_all(&settings.directory);
    let cache = settings.common.cache_home.join("menus/wallpaper");
    let _ = fs::create_dir_all(&cache);
    let all = wallpapers(&settings.directory, &cache);
    let mut current = fs::read_link(&settings.current).ok().and_then(|path| Some(path.file_name()?.to_str()?.to_string()));
    let folder = match env::home_dir().and_then(|home| settings.directory.strip_prefix(home).ok().map(Path::to_path_buf)) { Some(rest) => format!("~/{}", rest.display()), None => settings.directory.display().to_string() };
    let view = |busy, unreadable: bool| View {
        // The current one is drawn in secondary, and in light mode primary is often the same as that
        id: "main".into(), layout: Layout::Tiles, columns: 3, width: Width::Wide, accent: Accent::Tertiary, search: Search::Title, icon: Icon::name("find"),
        placeholder: Some("Find a Wallpaper…".into()), empty: Some(format!("No pictures in {folder}")), busy,
        status: unreadable.then(|| "Some pictures cannot be read".into()),
        other: Some(Other::new("none", "No wallpaper with this name", When::Nomatch)), ..Default::default()
    };
    shell.view(View { select: current.clone(), ..view(false, false) });
    let there: Vec<bool> = all.iter().map(|wallpaper| ready(&wallpaper.small)).collect();
    shell.rows(all.iter().zip(&there).map(|(wallpaper, there)| Row {
        image: there.then(|| wallpaper.small.clone()), state: if current.as_ref() == Some(&wallpaper.name) { CURRENT.into() } else { vec![] },
        ..Row::new(wallpaper.name.clone(), title(&wallpaper.name))
    }).collect());

    // First those around the selected one, they are in the window
    let at = all.iter().position(|wallpaper| current.as_ref() == Some(&wallpaper.name)).unwrap_or(0);
    let wanted: HashSet<PathBuf> = all.iter().map(|wallpaper| wallpaper.small.clone()).collect();
    let mut missing: Vec<(usize, Wallpaper)> = all.into_iter().enumerate().zip(there).filter(|(_, there)| !there).map(|(wallpaper, _)| wallpaper).collect();
    missing.sort_by_key(|(i, _)| i.abs_diff(at));
    let mut workers = missing.len().min(WORKERS);
    let missing = Arc::new(Mutex::new(VecDeque::from(missing)));
    let mut unreadable = false;
    for _ in 0..workers {
        let (shell, missing, magick, directory) = (shell.clone(), missing.clone(), settings.magick.clone(), settings.directory.clone());
        job(&shell.events(), SMALL, move || {
            let mut unreadable = false;
            loop {
                let next = missing.lock().ok().and_then(|mut missing| missing.pop_front());
                let Some((_, Wallpaper { name, extension, small })) = next.filter(|_| !shell.is_closed()) else { return unreadable };
                let made = shrink(&magick, &directory.join(&name), &extension, &small).is_ok();
                unreadable |= !made;
                // Without one the tile has a sign in its place. Never the original, that could be 100 MiB
                let (image, icon) = if made { (Some(small), None) } else { (None, Icon::name("warning")) };
                shell.update(Update { id: name, image, icon, ..Default::default() });
            }
        });
    }
    if workers > 0 { shell.view(view(true, false)); }
    std::thread::spawn(move || clean(&cache, &wanted));

    let (mut set, mut theme) = (Line::new(SET, &settings.set), Line::new(THEME, &settings.theme));
    for event in &events {
        match event {
            Event::Shell(FromShell::Pick(pick)) if !pick.id.is_empty() => {
                if settings.directory.join(&pick.id).is_file() { set.push(&shell, pick.id); }
                else {
                    shell.remove(vec![pick.id.clone()]);
                    shell.error(format!("{} is gone", title(&pick.id)));
                }
            }
            Event::Done(SMALL, some) => { workers -= 1; unreadable |= take::<bool>(some) }
            Event::Done(SET, ended) => {
                let (worked, name) = (take::<Result<(), RunError>>(ended).is_ok(), set.ended(&shell));
                if worked {
                    let state = |id: &str, state| { shell.update(Update { id: id.into(), state: Some(state), ..Default::default() }); };
                    if let Some(old) = current.replace(name.clone()) { state(&old, vec![]) }
                    state(&name, CURRENT.into());
                    theme.push(&shell, name.clone());
                }
                // The next one says it for both
                if set.idle() { tell(&shell, &settings, worked, &name, "Could not set the wallpaper") }
            }
            Event::Done(THEME, ended) => {
                let (worked, name) = (take::<Result<(), RunError>>(ended).is_ok(), theme.ended(&shell));
                if !worked && theme.idle() { tell(&shell, &settings, false, &name, "Could not change the colors") }
            }
            Event::Shell(FromShell::Closed(_)) => {}
            _ => continue,
        }
        let busy = workers > 0 || !set.idle() || !theme.idle();
        if shell.is_closed() { if !busy { return } } else { shell.view(view(busy, unreadable)); }
    }
}

/// In the window, or in a notification if that is closed
fn tell(shell: &Shell, settings: &Settings, worked: bool, name: &str, failed: &str) {
    match (shell.is_closed(), worked) {
        (false, true) => { shell.note("Wallpaper set"); }
        (false, false) => { shell.error(failed); }
        (true, true) => {
            let picture = settings.directory.join(name);
            let _ = run::detached(&run::argv(&settings.common.notify, ["-u", "low", "-e", "-i", &picture.to_string_lossy(), "-h", "string:synchronous:wallpaper-change", "-t", "1800", "--", "New Wallpaper:", name]));
        }
        (true, false) => crate::common::notify::send(&settings.common, Notice { title: failed, body: name, icon: "nix-mascot-confused", urgency: Urgency::Critical, ..Default::default() }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn titles() {
        for (name, wanted) in [("New_York-Subway.jpg", "New York Subway"), ("v1.2_final.PNG", "v1.2 final"), ("Vögel.heic", "Vögel")] { assert_eq!(title(name), wanted) }
    }

    #[test]
    fn names_of_small_pictures() {
        assert_eq!(small_name("a.jpg", 7), "a.jpg-7.jpg");
        let longest = "x".repeat(249);
        assert_eq!(small_name(&longest, 7), format!("{longest}-7.jpg"));
        for name in ["x".repeat(250), format!("x{}", "ä".repeat(127)), "🌅".repeat(63)] {
            let small = small_name(&name, 1_800_000_000);
            assert!((250..=NAME_MAX).contains(&small.len()) && small.ends_with("-1800000000.jpg"), "{small}");
            assert_ne!(small, small_name(&name.replacen(&name[name.len() - 4..], "abcd", 1), 1_800_000_000));
        }
    }
}
