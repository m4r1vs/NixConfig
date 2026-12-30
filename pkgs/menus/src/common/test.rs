//! For the tests, here and in `tests/`: a menu without a window, fake programs and a fake server.
//!
//! ```no_run
//! use menus::common::{prelude::*, test::{Menu, fakes}};
//! # #[derive(serde::Deserialize)] struct Settings {}
//! # fn run(_: Shell, _: Receiver<Event>, _: Settings, _: Vec<String>) {}
//! let fakes = fakes();
//! let settings: Settings = fakes.settings(serde_json::json!({"powermode": fakes.program("powermode")}));
//! let mut menu = Menu::start(run, settings);
//! menu.pick("performance");
//! menu.until("the menu closes", |message| matches!(message, wayland_shell_protocol::ToShell::Close(_)));
//! assert_eq!(fakes.calls("powermode")[0].args, ["performance"]);
//! menu.end();
//! ```
use super::{Run, shell::Shell};
use serde::de::DeserializeOwned;
use std::{
    collections::BTreeMap,
    env, fs,
    io::{self, BufRead, BufReader, Read, Write},
    net::{TcpListener, TcpStream},
    os::unix::fs::{MetadataExt, symlink},
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex,
        atomic::{AtomicU32, Ordering},
        mpsc::{Receiver, Sender, channel},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use wayland_shell_protocol::{Back, Closed, FromShell, Pick, Reason, Select, Slide, Text, ToShell};

/// How long a test waits for something
const LIMIT: Duration = Duration::from_secs(10);

/// Ends the tests with 97 if they could reach the real session or the files of the user. Everything here that
/// starts something calls it, see test/isolated.sh
pub fn isolated() {
    let refuse = |why: &str| {
        // Past the capture of the test harness
        let _ = writeln!(
            io::stderr(),
            "refusing to test, {why}: use test/isolated.sh"
        );
        std::process::exit(97)
    };
    if env::var("ISOLATED").as_deref() != Ok("1") {
        refuse("this is not isolated")
    }
    let uid = fs::metadata("/proc/self")
        .map_or(u32::MAX, |me| me.uid())
        .to_string();
    let users = fs::read_to_string("/etc/passwd").unwrap_or_default();
    let real = users
        .lines()
        .map(|line| line.split(':').collect::<Vec<_>>())
        .find(|user| user.get(2) == Some(&uid.as_str()))
        .and_then(|user| user.get(5).map(PathBuf::from));
    let home = PathBuf::from(env::var_os("HOME").unwrap_or_default());
    let empty = fs::read_dir(&home).map_or(true, |mut files| files.next().is_none());
    if real.is_none_or(|real| real == home) && !empty {
        refuse("this is the home of the user")
    }
}

/// A menu that runs in the test, with channels in place of its window
pub struct Menu {
    shell: Shell,
    from: Receiver<String>,
    seen: Vec<String>,
    view: String,
    thread: JoinHandle<()>,
}

/// Each line that is written
struct Lines {
    to: Sender<String>,
    line: Vec<u8>,
}
impl Write for Lines {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        for part in data.split_inclusive(|&byte| byte == b'\n') {
            self.line.extend_from_slice(part);
            if self.line.pop_if(|byte| *byte == b'\n').is_some() {
                self.to
                    .send(String::from_utf8(std::mem::take(&mut self.line)).expect("UTF-8"))
                    .map_err(io::Error::other)?;
            }
        }
        Ok(data.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl Menu {
    pub fn start<S: Send + 'static>(run: Run<S>, settings: S) -> Self {
        Self::start_with(run, settings, &[])
    }
    /// With the arguments that come after the settings
    pub fn start_with<S: Send + 'static>(run: Run<S>, settings: S, args: &[&str]) -> Self {
        isolated();
        let (to, from) = channel();
        let (shell, events) = Shell::new(Lines { to, line: vec![] });
        let (window, args) = (shell.clone(), args.iter().map(|&arg| arg.into()).collect());
        Self {
            shell,
            from,
            seen: vec![],
            view: String::new(),
            thread: thread::spawn(move || run(window, events, settings, args)),
        }
    }

    pub fn send(&self, event: FromShell) {
        self.shell.deliver(event)
    }
    /// Enter on a row of the page that was seen last
    pub fn pick(&self, id: &str) {
        self.act(id, "", "")
    }
    /// With an action, or a text that is no row (`id` is empty then)
    pub fn act(&self, id: &str, action: &str, query: &str) {
        self.send(FromShell::Pick(Pick {
            view: self.view.clone(),
            id: id.into(),
            ids: vec![],
            action: action.into(),
            query: query.into(),
        }))
    }
    /// Something was typed, for `"input": "query"`
    pub fn query(&self, text: &str) {
        self.send(FromShell::Query(Text {
            view: self.view.clone(),
            text: text.into(),
        }))
    }
    pub fn select(&self, id: &str) {
        self.send(FromShell::Select(Select {
            view: self.view.clone(),
            id: id.into(),
        }))
    }
    pub fn slide(&self, id: &str, value: f64, done: bool) {
        self.send(FromShell::Slide(Slide {
            view: self.view.clone(),
            id: id.into(),
            value,
            done,
        }))
    }
    pub fn submit(&self, text: &str) {
        self.send(FromShell::Submit(Text {
            view: self.view.clone(),
            text: text.into(),
        }))
    }
    pub fn back(&self) {
        self.send(FromShell::Back(Back {
            view: self.view.clone(),
        }))
    }
    pub fn closed(&self, reason: Reason) {
        self.send(FromShell::Closed(Closed { reason }))
    }

    /// The next message, or `None` if there is none in this time
    pub fn next(&mut self, time: Duration) -> Option<ToShell> {
        let line = self.from.recv_timeout(time).ok()?;
        let message = serde_json::from_str(&line)
            .unwrap_or_else(|error| panic!("the shell would not understand {line}: {error}"));
        if let ToShell::View(view) = &message {
            self.view = view.id.clone()
        }
        self.seen.push(line);
        Some(message)
    }
    /// Skips messages up to the first one that is right, and returns it. `what` is for the error
    pub fn until(&mut self, what: &str, right: impl Fn(&ToShell) -> bool) -> ToShell {
        self.find(what, |message| right(&message).then_some(message))
    }
    /// The same with a part of the message as the result
    pub fn find<T>(&mut self, what: &str, part: impl Fn(ToShell) -> Option<T>) -> T {
        let end = Instant::now() + LIMIT;
        while let Some(message) = self.next(end.saturating_duration_since(Instant::now())) {
            if let Some(part) = part(message) {
                return part;
            }
        }
        panic!("waited for: {what}\n{}", self.seen.join("\n"))
    }
    /// All messages up to now, one line of JSON each, to compare them with a recorded file
    pub fn log(&mut self) -> &[String] {
        while self.next(Duration::ZERO).is_some() {}
        &self.seen
    }
    /// Closes the window and waits until the menu has ended
    pub fn end(self) {
        if !self.shell.is_closed() {
            self.closed(Reason::Cancelled)
        }
        let end = Instant::now() + LIMIT;
        while !self.thread.is_finished() {
            assert!(
                Instant::now() < end,
                "the menu does not end with its window"
            );
            thread::sleep(Duration::from_millis(2));
        }
        if let Err(panic) = self.thread.join() {
            std::panic::resume_unwind(panic)
        }
    }
}

/// Programs that write down how they were called and answer what the test says. They are test/fake-bin/answer
/// under other names, in a directory that is deleted at the end
pub struct Fakes {
    dir: PathBuf,
}

#[derive(Clone, Debug, Default)]
pub struct Answer {
    pub out: String,
    pub err: String,
    pub code: i32,
    /// Seconds before it answers
    pub wait: f32,
}
impl From<&str> for Answer {
    fn from(out: &str) -> Self {
        Self {
            out: out.into(),
            ..Default::default()
        }
    }
}
impl From<String> for Answer {
    fn from(out: String) -> Self {
        Self {
            out,
            ..Default::default()
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Call {
    pub args: Vec<String>,
    pub input: String,
}

pub fn fakes() -> Fakes {
    static NEXT: AtomicU32 = AtomicU32::new(0);
    isolated();
    let dir = env::temp_dir().join(format!(
        "menus-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    for name in ["config", "cache", "runtime"] {
        fs::create_dir_all(dir.join(name)).expect("temporary directory")
    }
    Fakes { dir }
}

impl Fakes {
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// The path of a fake program, which does nothing and succeeds until it gets an answer
    pub fn program(&self, name: &str) -> String {
        let path = self.dir.join(name);
        if !path.exists() {
            // A link, as a script that was just written may still be open for writing in another thread
            symlink(
                Path::new(env!("CARGO_MANIFEST_DIR")).join("test/fake-bin/answer"),
                &path,
            )
            .expect("link");
            fs::create_dir_all(self.dir.join(format!("{name}.answers"))).expect("answers");
        }
        path.to_str().expect("UTF-8").into()
    }

    /// What a program answers if its arguments start with these words. The longest ones that fit count, and
    /// `""` is for all others
    pub fn answer(&self, name: &str, args: &str, answer: impl Into<Answer>) {
        let (answer, _) = (answer.into(), self.program(name));
        let key = if args.is_empty() {
            "default".into()
        } else {
            args.replace(['/', '\n'], "_")
        };
        let file = |end: &str| self.dir.join(format!("{name}.answers/{key}{end}"));
        fs::write(file(".err"), answer.err).expect("answer");
        fs::write(file(".code"), answer.code.to_string()).expect("answer");
        fs::write(file(".wait"), answer.wait.to_string()).expect("answer");
        fs::write(file(""), answer.out).expect("answer");
    }

    /// How a program was called, in this order
    pub fn calls(&self, name: &str) -> Vec<Call> {
        let calls = fs::read_to_string(self.dir.join(format!("{name}.calls"))).unwrap_or_default();
        calls
            .split_terminator('\x1e')
            .map(|call| {
                let (args, input) = call.split_once('\x1d').expect("a whole record");
                Call {
                    args: args.split_terminator('\x1f').map(String::from).collect(),
                    input: input.into(),
                }
            })
            .collect()
    }
    /// The same as soon as there are this many, for a program that nobody waits for
    pub fn wait(&self, name: &str, count: usize) -> Vec<Call> {
        let end = Instant::now() + LIMIT;
        loop {
            let calls = self.calls(name);
            if calls.len() >= count {
                return calls;
            }
            assert!(
                Instant::now() < end,
                "{name} was called {} times, not {count}",
                calls.len()
            );
            thread::sleep(Duration::from_millis(5));
        }
    }

    /// Settings of a menu: `own` on top of common ones with the fakes `notify`, `sound`, `copy`, `clipboard`,
    /// `paste`, `open` and `waybar`, the real curl, and directories below `dir`
    pub fn settings<S: DeserializeOwned>(&self, own: serde_json::Value) -> S {
        let mut all = serde_json::json!({
            "notify": [self.program("notify")], "sound": [self.program("sound")], "copy": [self.program("copy")], "clipboard": [self.program("clipboard")],
            "paste": [self.program("paste")], "open": [self.program("open")], "waybar_signal": [self.program("waybar")], "curl": which("curl"),
            "locale": "C.UTF-8", "config_home": self.dir.join("config"), "cache_home": self.dir.join("cache"), "runtime_dir": self.dir.join("runtime"),
        });
        all.as_object_mut()
            .expect("object")
            .extend(own.as_object().expect("an object").clone());
        serde_json::from_value(all).expect("settings")
    }
}
impl Drop for Fakes {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

/// The path of a program that the tests really use
pub fn which(name: &str) -> PathBuf {
    env::split_paths(&env::var_os("PATH").unwrap_or_default())
        .map(|dir| dir.join(name))
        .find(|path| path.is_file())
        .unwrap_or_else(|| panic!("the tests need {name}"))
}

/// A web server on this machine
pub struct Server {
    pub url: String,
    seen: Arc<Mutex<Vec<Request>>>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Request {
    pub method: String,
    /// With the query
    pub path: String,
    /// By their names in lower case
    pub headers: BTreeMap<String, String>,
    pub body: String,
}
#[derive(Clone, Debug)]
pub struct Response {
    pub status: u16,
    pub headers: Vec<(String, String)>,
    pub body: String,
}
impl Default for Response {
    fn default() -> Self {
        Self {
            status: 200,
            headers: vec![],
            body: String::new(),
        }
    }
}
impl From<&str> for Response {
    fn from(body: &str) -> Self {
        Self {
            body: body.into(),
            ..Default::default()
        }
    }
}

/// Answers with what `routes` says for a request, several at once
pub fn server(routes: impl Fn(&Request) -> Response + Send + Sync + 'static) -> Server {
    isolated();
    let listener = TcpListener::bind("127.0.0.1:0").expect("a port");
    let server = Server {
        url: format!("http://{}", listener.local_addr().expect("address")),
        seen: Arc::default(),
    };
    let (seen, routes) = (server.seen.clone(), Arc::new(routes));
    thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let (seen, routes) = (seen.clone(), routes.clone());
            thread::spawn(move || {
                let request = request(&stream)?;
                seen.lock().ok()?.push(request.clone());
                let Response {
                    status,
                    headers,
                    body,
                } = routes(&request);
                let headers: String = headers
                    .into_iter()
                    .map(|(name, value)| format!("{name}: {value}\r\n"))
                    .collect();
                write!(&stream, "HTTP/1.1 {status} Status\r\n{headers}Content-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len()).ok()
            });
        }
    });
    server
}
impl Server {
    /// In the order in which they came
    pub fn requests(&self) -> Vec<Request> {
        self.seen.lock().expect("requests").clone()
    }
}

fn request(stream: &TcpStream) -> Option<Request> {
    let mut from = BufReader::new(stream);
    let mut line = || {
        let mut line = String::new();
        from.read_line(&mut line).ok()?;
        Some(line.trim_end().to_string())
    };
    let first = line()?;
    let mut words = first.split(' ').map(String::from);
    let (method, path) = (words.next()?, words.next()?);
    let mut headers = BTreeMap::new();
    while let Some((name, value)) = line()?.split_once(':') {
        headers.insert(name.to_ascii_lowercase(), value.trim().to_string());
    }
    let mut body = vec![
        0;
        headers
            .get("content-length")
            .and_then(|n| n.parse().ok())
            .unwrap_or(0)
    ];
    from.read_exact(&mut body).ok()?;
    Some(Request {
        method,
        path,
        headers,
        body: String::from_utf8_lossy(&body).into_owned(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::common::{prelude::Event, run::run};

    #[test]
    fn a_fake_program_answers_by_its_arguments() {
        let fakes = fakes();
        let program = fakes.program("wpctl");
        let call = |args: &[&str]| {
            run(&[&[program.as_str()], args].concat(), None, LIMIT).map(|output| output.stdout)
        };
        assert_eq!(call(&["status"]), Ok(String::new()));
        fakes.answer("wpctl", "", "other");
        fakes.answer("wpctl", "set volume", "volume");
        fakes.answer(
            "wpctl",
            "set volume /dev/snd",
            Answer {
                out: "one\ntwo\n".into(),
                err: "error: no".into(),
                code: 3,
                ..Default::default()
            },
        );
        assert_eq!(call(&["status"]), Ok("other".into()));
        assert_eq!(call(&["set", "volume", "5%"]), Ok("volume".into()));
        assert_eq!(
            call(&["set", "volume", "/dev/snd"])
                .unwrap_err()
                .to_string(),
            "error: no"
        );
        run(&[&program, "a b", "", "c\nd"], Some(b"input"), LIMIT).unwrap();
        let calls = fakes.calls("wpctl");
        assert_eq!(calls.len(), 5);
        assert_eq!(
            calls[4],
            Call {
                args: vec!["a b".into(), "".into(), "c\nd".into()],
                input: "input".into()
            }
        );
        assert!(fakes.calls("never").is_empty());
    }

    #[test]
    fn a_menu_without_a_window() {
        fn echo(shell: Shell, events: Receiver<Event>, greeting: String, args: Vec<String>) {
            shell.view(wayland_shell_protocol::View {
                id: "main".into(),
                placeholder: Some(greeting + &args[0]),
                ..Default::default()
            });
            for event in events {
                match event {
                    Event::Shell(FromShell::Pick(pick)) => {
                        shell.note(format!("{} on {} with {}", pick.id, pick.view, pick.query));
                    }
                    Event::Shell(FromShell::Closed(_)) => return,
                    _ => {}
                }
            }
        }
        let mut menu = Menu::start_with(echo, "Hello ".into(), &["you"]);
        assert_eq!(
            menu.find("the page", |m| match m {
                ToShell::View(view) => view.placeholder,
                _ => None,
            }),
            "Hello you"
        );
        menu.act("row", "", "typed");
        menu.until(
            "the note",
            |m| matches!(m, ToShell::Note(note) if note.text == "row on main with typed"),
        );
        assert_eq!(menu.next(Duration::from_millis(20)), None);
        assert_eq!(
            menu.log()[1],
            r#"{"note":{"text":"row on main with typed"}}"#
        );
        menu.end();
    }
}
