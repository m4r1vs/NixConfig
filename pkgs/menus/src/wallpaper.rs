//! Wallpapers. The window closes with the choice.
//!
//! Setting one has two halves of `custom-wallpaper-theme`: the picture, which is there at once, and all the colors that
//! come from it, which take a while. The notification does not wait for them
use crate::common::{notify, prelude::*, run, text};
use std::{collections::{HashSet, VecDeque}, fs, os::unix::fs::{MetadataExt, symlink}, path::{Path, PathBuf}, sync::{Arc, Mutex, atomic::{AtomicU32, Ordering}}, time::SystemTime};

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
const LIMIT: Duration = Duration::from_secs(60);

/// The longest name of a file, in bytes
const NAME_MAX: usize = 255;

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

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let _ = fs::create_dir_all(&settings.directory);
    let cache = settings.common.cache_home.join("menus/wallpaper");
    let _ = fs::create_dir_all(&cache);
    let all = wallpapers(&settings.directory, &cache);
    let current = fs::read_link(&settings.current).ok().and_then(|path| Some(path.file_name()?.to_str()?.to_string()));
    let view = |busy, unreadable: bool| View {
        id: "main".into(), layout: Layout::Tiles, columns: 3, width: Width::Wide, accent: Accent::Secondary, search: Search::Title, icon: Icon::name("find"),
        placeholder: Some("Find a Wallpaper…".into()), empty: Some(format!("No pictures in {}", text::path(&settings.directory))), busy,
        status: unreadable.then(|| "Some pictures cannot be read".into()), ..Default::default()
    };
    shell.view(View { select: current.clone(), ..view(false, false) });
    let there: Vec<bool> = all.iter().map(|wallpaper| ready(&wallpaper.small)).collect();
    shell.rows(all.iter().zip(&there).map(|(wallpaper, there)| Row {
        image: there.then(|| wallpaper.small.clone()), state: if current.as_ref() == Some(&wallpaper.name) { vec![State::Active] } else { vec![] },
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

    let name = loop {
        match events.recv() {
            Ok(Event::Shell(FromShell::Pick(pick))) if !pick.id.is_empty() => {
                if settings.directory.join(&pick.id).is_file() { break pick.id }
                shell.remove(vec![pick.id.clone()]);
                shell.error(format!("{} is gone", title(&pick.id)));
            }
            Ok(Event::Done(SMALL, some)) => {
                workers -= 1;
                unreadable |= take::<bool>(some);
                shell.view(view(workers > 0, unreadable));
            }
            // What was picked just before is read first
            Ok(Event::Shell(FromShell::Closed(_))) | Err(_) => return,
            _ => {}
        }
    };
    shell.close();
    let set = |command: &[String]| run::run(&run::argv(command, [&name]), None, LIMIT).is_ok();
    let failed = |title| notify::send(&settings.common, Notice { title, body: &name, icon: "nix-mascot-confused", urgency: Urgency::Critical, ..Default::default() });
    if !set(&settings.set) { return failed("Could not set the wallpaper") }
    let picture = settings.directory.join(&name);
    notify::send(&settings.common, Notice { title: "New Wallpaper:", body: &name, picture: &picture.to_string_lossy(), urgency: Urgency::Low, tag: "wallpaper-change", ms: 1800, transient: true, ..Default::default() });
    if !set(&settings.theme) { failed("Could not change the colors") }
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
