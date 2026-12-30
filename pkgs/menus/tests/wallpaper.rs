#![cfg(feature = "wallpaper")]
use menus::{common::test::{Answer, Fakes, Menu, fakes}, wallpaper::*};
use std::{collections::BTreeMap, ffi::OsStr, fs, os::unix::{ffi::OsStrExt, fs::symlink}, path::{Path, PathBuf}, time::Duration};
use wayland_shell_protocol::{Accent, Layout, Reason, Row, State, ToShell, Update, View, Width};

/// Made up pictures, and the first one is the current one
fn home(fakes: &Fakes, names: &[&str]) -> PathBuf {
    let dir = fakes.dir().join("Wallpapers");
    fs::create_dir_all(&dir).unwrap();
    for name in names { fs::write(dir.join(name), "made up").unwrap() }
    if let Some(name) = names.first() { symlink(dir.join(name), fakes.dir().join("current")).unwrap() }
    dir
}
fn start(fakes: &Fakes) -> Menu {
    let magick = fakes.dir().join("magick");
    if !magick.exists() { symlink(Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/wallpaper/magick"), &magick).unwrap() }
    Menu::start(run, fakes.settings::<Settings>(serde_json::json!({
        "directory": fakes.dir().join("Wallpapers"), "current": fakes.dir().join("current"), "set": [fakes.program("theme"), "--wallpaper"], "theme": [fakes.program("theme"), "--theme"], "magick": magick,
    })))
}
fn rows(menu: &mut Menu) -> Vec<Row> { menu.find("the tiles", |m| match m { ToShell::Rows(rows) => Some(rows), _ => None }) }
fn update(menu: &mut Menu) -> Update { menu.find("a change of a tile", |m| match m { ToShell::Update(update) => Some(update), _ => None }) }
fn picture(menu: &mut Menu) -> Update { menu.find("a picture", |m| match m { ToShell::Update(update) if update.image.is_some() => Some(update), _ => None }) }
fn idle(menu: &mut Menu) -> View { menu.find("a page that is not busy", |m| match m { ToShell::View(view) if !view.busy => Some(*view), _ => None }) }
fn note(menu: &mut Menu) { menu.until("the note", |m| matches!(m, ToShell::Note(note) if note.text == "Wallpaper set")); }
fn runs(fakes: &Fakes) -> Vec<String> { fakes.calls("theme").into_iter().map(|c| c.args.join(" ")).collect() }
fn small(fakes: &Fakes) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(fakes.dir().join("cache/menus/wallpaper")).unwrap().map(|f| f.unwrap().file_name().into_string().unwrap()).collect();
    names.sort();
    names
}

#[test]
fn the_window_does_not_wait_for_small_pictures() {
    let fakes = fakes();
    let dir = home(&fakes, &["New_York.jpg", "a-dune.PNG", "b.webp", "c.gif", "d.heic", "e.jpeg", ".hidden.jpg", "notes.txt", "jpg"]);
    fs::create_dir(dir.join("folder.jpg")).unwrap();
    fs::write(dir.join(OsStr::from_bytes(b"latin\xe9.jpg")), "").unwrap();
    symlink(dir.join("b.webp"), dir.join("f.jpg")).unwrap();
    symlink("/nowhere", dir.join("g.jpg")).unwrap();
    fs::write(fakes.dir().join("slow"), "").unwrap();
    let mut menu = start(&fakes);
    let view = menu.find("the page", |m| match m { ToShell::View(view) => Some(*view), _ => None });
    assert_eq!((view.layout, view.columns, view.width, view.select.as_deref(), view.placeholder.as_deref()), (Layout::Tiles, 3, Width::Wide, Some("New_York.jpg"), Some("Find a Wallpaper…")));
    // The shell draws the current one in secondary, so the selected one needs another color
    assert_eq!(view.accent, Accent::Tertiary);
    let rows = rows(&mut menu);
    assert_eq!(rows.iter().map(|r| (r.id.as_str(), r.title.as_str())).collect::<Vec<_>>(), [("a-dune.PNG", "a dune"), ("b.webp", "b"), ("c.gif", "c"), ("d.heic", "d"), ("e.jpeg", "e"), ("f.jpg", "f"), ("New_York.jpg", "New York")]);
    assert!(rows.iter().all(|r| r.image.is_none()));
    assert_eq!(rows.iter().filter(|r| !r.state.is_empty()).map(|r| (r.id.as_str(), r.state.as_slice())).collect::<Vec<_>>(), [("New_York.jpg", [State::Active, State::Pinned].as_slice())]);
    menu.until("busy", |m| matches!(m, ToShell::View(view) if view.busy));
    assert_eq!(menu.next(Duration::from_millis(100)), None);
    // The nearest ones first
    let calls = || fs::read_to_string(fakes.dir().join("magick.calls")).unwrap_or_default();
    // A slow machine is still starting them
    let _ = (0..50).find(|_| calls().lines().count() >= 4 || { std::thread::sleep(Duration::from_millis(100)); false });
    let begun = calls();
    let mut begun: Vec<&str> = begun.lines().map(|l| l.split('|').next().unwrap().rsplit('/').next().unwrap()).collect();
    begun.sort();
    assert_eq!(begun, ["New_York.jpg", "d.heic", "e.jpeg", "f.jpg"]);
    fs::remove_file(fakes.dir().join("slow")).unwrap();
    let made: BTreeMap<String, PathBuf> = (0..7).map(|_| update(&mut menu)).map(|u| (u.id, u.image.unwrap())).collect();
    for (id, path) in &made { assert_eq!(fs::read_to_string(path).unwrap(), format!("small {}", dir.join(id).display())) }
    idle(&mut menu);
    menu.end();
    assert_eq!(small(&fakes).len(), 7);
}

#[test]
fn small_pictures_are_kept_and_cleaned() {
    let fakes = fakes();
    let dir = home(&fakes, &["one.jpg", "two.jpg", "broken.jpg", "100%d [1]*.jpg"]);
    let mut menu = start(&fakes);
    assert!(rows(&mut menu).iter().all(|r| r.image.is_none()));
    let made: Vec<String> = (0..3).map(|_| picture(&mut menu).id).collect();
    assert!(!made.contains(&"broken.jpg".to_string()));
    idle(&mut menu);
    menu.end();
    assert!(small(&fakes).iter().all(|name| !name.starts_with('.')));
    let calls = || fs::read_to_string(fakes.dir().join("magick.calls")).unwrap();
    // What ImageMagick gets never has the odd name in it
    assert!(calls().lines().all(|line| line.split_once('|').is_some_and(|(_, args)| args.contains("-auto-orient -thumbnail 688x388^ -gravity center") && !args.contains("%d"))));

    // One is gone, one has changed, and one is as it was
    fs::remove_file(dir.join("two.jpg")).unwrap();
    fs::remove_file(dir.join("broken.jpg")).unwrap();
    fs::File::options().write(true).open(dir.join("one.jpg")).unwrap().set_modified(std::time::SystemTime::UNIX_EPOCH + Duration::from_secs(1000)).unwrap();
    let before = calls().lines().count();
    let mut menu = start(&fakes);
    assert_eq!(rows(&mut menu).iter().map(|r| (r.id.as_str(), r.image.is_some())).collect::<Vec<_>>(), [("100%d [1]*.jpg", true), ("one.jpg", false)]);
    assert_eq!(update(&mut menu).id, "one.jpg");
    idle(&mut menu);
    menu.end();
    assert_eq!(calls().lines().count(), before + 1);
    let end = std::time::Instant::now() + Duration::from_secs(5);
    while small(&fakes).len() != 2 { assert!(std::time::Instant::now() < end, "{:?}", small(&fakes)); std::thread::sleep(Duration::from_millis(5)) }
    assert!(small(&fakes).contains(&"one.jpg-1000.jpg".to_string()));
}

#[test]
fn a_picture_that_cannot_be_read_says_so() {
    let fakes = fakes();
    home(&fakes, &["a.jpg", "broken.png"]);
    let mut menu = start(&fakes);
    let updates: BTreeMap<String, Update> = (0..2).map(|_| update(&mut menu)).map(|u| (u.id.clone(), u)).collect();
    let icon = |id: &str| updates[id].icon.as_ref().and_then(|icon| icon.name.as_deref());
    assert_eq!((updates["a.jpg"].image.is_some(), icon("a.jpg")), (true, None));
    // Never the original instead of it
    assert_eq!((updates["broken.png"].image.is_some(), icon("broken.png")), (false, Some("warning")));
    assert_eq!(idle(&mut menu).status.as_deref(), Some("Some pictures cannot be read"));
    // It can be chosen all the same
    menu.pick("broken.png");
    note(&mut menu);
    assert_eq!(idle(&mut menu).status.as_deref(), Some("Some pictures cannot be read"));
    menu.end();

    let fakes = menus::common::test::fakes();
    home(&fakes, &["a.jpg"]);
    let mut menu = start(&fakes);
    picture(&mut menu);
    assert_eq!(idle(&mut menu).status, None);
    menu.end();
}

#[test]
fn names_as_long_as_a_file_can_have() {
    let fakes = fakes();
    // The first two only differ at the end, and ä is two bytes
    let names = [format!("{}1.jpg", "L".repeat(250)), format!("{}2.jpg", "L".repeat(250)), format!("a{}.jpeg", "ä".repeat(124))];
    assert!(names.iter().all(|name| name.len() >= 254));
    home(&fakes, &names.each_ref().map(String::as_str));
    let mut menu = start(&fakes);
    let made: BTreeMap<String, PathBuf> = (0..3).map(|_| picture(&mut menu)).map(|u| (u.id, u.image.unwrap())).collect();
    for name in &names { assert_eq!(fs::read_to_string(&made[name]).unwrap(), format!("small {}", fakes.dir().join("Wallpapers").join(name).display())) }
    idle(&mut menu);
    menu.end();
    // And they are found again
    let mut menu = start(&fakes);
    assert!(rows(&mut menu).iter().all(|r| r.image.is_some()));
    menu.end();
    assert_eq!(small(&fakes).len(), 3);
}

#[test]
fn several_can_be_tried() {
    let fakes = fakes();
    home(&fakes, &["a.jpg", "b.jpg", "c.jpg", "d.jpg"]);
    fakes.answer("theme", "--wallpaper", Answer { wait: 0.15, ..Default::default() });
    fakes.answer("theme", "--theme", Answer { wait: 1.5, ..Default::default() });
    let mut menu = start(&fakes);
    idle(&mut menu);
    menu.log();
    menu.pick("b.jpg");
    note(&mut menu);
    let changes: Vec<_> = menu.log().iter().filter(|line| line.contains("\"state\"") && line.contains("update")).cloned().collect();
    assert_eq!(changes, [r#"{"update":{"id":"a.jpg","state":[]}}"#, r#"{"update":{"id":"b.jpg","state":["active","pinned"]}}"#]);
    // While the colors of the first are not there yet, and faster than it can be
    menu.pick("a.jpg");
    menu.pick("c.jpg");
    menu.pick("d.jpg");
    note(&mut menu);
    idle(&mut menu);
    menu.end();
    let of = |what: &str| runs(&fakes).iter().filter_map(|run| run.strip_prefix(what).map(String::from)).collect::<Vec<_>>();
    assert_eq!((of("--wallpaper "), of("--theme ")), (vec!["b.jpg".into(), "a.jpg".into(), "d.jpg".into()], vec!["b.jpg".into(), "d.jpg".into()]));
    assert!(fakes.calls("notify").is_empty());
}

#[test]
fn failures_are_said() {
    let fakes = fakes();
    let dir = home(&fakes, &["a.jpg", "b.jpg", "c.jpg"]);
    fakes.answer("theme", "--wallpaper", Answer { code: 1, ..Default::default() });
    let mut menu = start(&fakes);
    idle(&mut menu);
    // The row that only says that nothing was found
    menu.act("", "none", "xyz");
    let error = |menu: &mut Menu| menu.find("the error", |m| match m { ToShell::Error(error) => Some(error.text), _ => None });
    menu.pick("b.jpg");
    assert_eq!(error(&mut menu), "Could not set the wallpaper");
    assert_eq!(runs(&fakes), ["--wallpaper b.jpg"]);
    fakes.answer("theme", "--wallpaper", "");
    fakes.answer("theme", "--theme", Answer { code: 1, ..Default::default() });
    menu.pick("b.jpg");
    note(&mut menu);
    assert_eq!(error(&mut menu), "Could not change the colors");
    fs::remove_file(dir.join("c.jpg")).unwrap();
    menu.pick("c.jpg");
    menu.until("the tile goes", |m| matches!(m, ToShell::Remove(ids) if *ids == ["c.jpg"]));
    assert_eq!(error(&mut menu), "c is gone");
    menu.end();
    assert_eq!(runs(&fakes).len(), 3);
}

#[test]
fn the_colors_come_also_if_the_window_is_closed() {
    let fakes = fakes();
    let dir = home(&fakes, &["a.jpg", "b.jpg"]);
    fakes.answer("theme", "--wallpaper", Answer { wait: 0.2, ..Default::default() });
    let mut menu = start(&fakes);
    idle(&mut menu);
    menu.pick("b.jpg");
    menu.closed(Reason::Cancelled);
    menu.end();
    assert_eq!(runs(&fakes), ["--wallpaper b.jpg", "--theme b.jpg"]);
    assert_eq!(fakes.wait("notify", 1)[0].args, ["-u", "low", "-i", dir.join("b.jpg").to_str().unwrap(), "-h", "string:synchronous:wallpaper-change", "-t", "1800", "-e", "--", "New Wallpaper:", "b.jpg"]);
}

#[test]
fn without_pictures_it_says_so() {
    let fakes = fakes();
    let mut menu = start(&fakes);
    let view = menu.find("the page", |m| match m { ToShell::View(view) => Some(*view), _ => None });
    assert_eq!(view.empty, Some(format!("No pictures in {}", fakes.dir().join("Wallpapers").display())));
    menu.end();
    assert!(fakes.dir().join("Wallpapers").is_dir());
}
