//! The window: messages to it, and one stream of events with what the user does and what jobs found out
use std::{
    any::Any,
    io::{self, BufRead, Write},
    sync::{
        Arc, Condvar, Mutex, MutexGuard,
        atomic::{AtomicBool, Ordering},
        mpsc::{Receiver, Sender, channel},
    },
    thread::{self, JoinHandle},
    time::Duration,
};
use wayland_shell_protocol::{
    Closed, Empty, Failure, FromShell, Note, Preview, Reason, Row, ToShell, Update, View, read,
    write,
};

pub enum Event {
    Shell(FromShell),
    /// A `job` ended, with what it returned (`take`)
    Done(u64, Box<dyn Any + Send>),
    /// From `tick`
    Tick,
}

/// Rows in one message. A line may have 1 MiB
const BATCH: usize = 500;

/// Writes to the window, from any thread. Does nothing once it is closed
#[derive(Clone)]
pub struct Shell {
    out: Arc<Mutex<Box<dyn Write + Send>>>,
    closed: Arc<AtomicBool>,
    events: Sender<Event>,
}

impl Shell {
    pub(super) fn new(out: impl Write + Send + 'static) -> (Self, Receiver<Event>) {
        let (events, receiver) = channel();
        (
            Self {
                out: Arc::new(Mutex::new(Box::new(out))),
                closed: Arc::default(),
                events,
            },
            receiver,
        )
    }
    /// For `job` and `tick`
    pub fn events(&self) -> Sender<Event> {
        self.events.clone()
    }
    /// Known before the menu has read its last events. So one that returns because of this can miss an Enter, and has to
    /// wait for `Closed` or to look at all events first
    pub fn is_closed(&self) -> bool {
        self.closed.load(Ordering::Acquire)
    }

    /// `false` if the window is gone
    pub fn send(&self, message: ToShell) -> bool {
        self.send_all([message])
    }
    /// Without messages of other threads in between
    fn send_all(&self, messages: impl IntoIterator<Item = ToShell>) -> bool {
        let mut out = lock(&self.out);
        for message in messages {
            if self.is_closed() {
                return false;
            }
            if write(&mut *out, &message).is_err() {
                self.closed.store(true, Ordering::Release)
            }
        }
        !self.is_closed()
    }

    /// A new page, or with the same `id` a change of the one that is shown
    pub fn view(&self, view: View) -> bool {
        self.send(ToShell::View(Box::new(view)))
    }
    /// Adds rows at the end. Those with a known `id` keep their place
    pub fn rows(&self, rows: Vec<Row>) -> bool {
        self.send_all(batches(rows).map(ToShell::Rows))
    }
    /// The page has exactly these rows, in this order
    pub fn set(&self, rows: Vec<Row>) -> bool {
        let mut batches = batches(rows);
        let first = batches.next().unwrap_or_default();
        self.send_all(std::iter::once(ToShell::Set(first)).chain(batches.map(ToShell::Rows)))
    }
    pub fn row(&self, row: Row) -> bool {
        self.send(ToShell::Row(row))
    }
    pub fn update(&self, update: Update) -> bool {
        self.send(ToShell::Update(update))
    }
    pub fn remove(&self, ids: Vec<String>) -> bool {
        self.send(ToShell::Remove(ids))
    }
    /// Stays until the user tries again. An empty one removes it
    pub fn error(&self, text: impl Into<String>) -> bool {
        self.send(ToShell::Error(Failure { text: text.into() }))
    }
    /// Something worked, for a menu that stays open
    pub fn note(&self, text: impl Into<String>) -> bool {
        self.send(ToShell::Note(Note { text: text.into() }))
    }
    /// What is beside the list. The shell drops it if another row is selected by now
    pub fn preview(&self, preview: Preview) -> bool {
        self.send(ToShell::Preview(Box::new(preview)))
    }
    /// All rows are there
    pub fn done(&self) -> bool {
        self.send(ToShell::Done(Empty {}))
    }
    /// Asks the window to close. `Closed` comes as an event when it is gone and the focus is back
    pub fn close(&self) -> bool {
        self.send(ToShell::Close(Empty {}))
    }

    /// What the shell sent
    pub(super) fn deliver(&self, message: FromShell) {
        if matches!(message, FromShell::Closed(_)) {
            self.closed.store(true, Ordering::Release)
        }
        let _ = self.events.send(Event::Shell(message));
    }
    /// Until the window is closed. There is always a `Closed`, also if the shell just ends
    fn listen(&self, mut input: impl BufRead) {
        while let Ok(Some(message)) = read(&mut input) {
            let last = matches!(message, FromShell::Closed(_));
            self.deliver(message);
            if last {
                return;
            }
        }
        self.deliver(FromShell::Closed(Closed {
            reason: Reason::Error,
        }));
    }
}

fn batches(rows: Vec<Row>) -> impl Iterator<Item = Vec<Row>> {
    let mut rows = rows.into_iter();
    std::iter::from_fn(move || {
        Some(rows.by_ref().take(BATCH).collect::<Vec<_>>()).filter(|batch| !batch.is_empty())
    })
}

fn lock<T: ?Sized>(what: &Mutex<T>) -> MutexGuard<'_, T> {
    what.lock().unwrap_or_else(|broken| broken.into_inner())
}

/// The window that started this program. The events do not end by themselves, a menu returns after `Closed`
pub fn start() -> (Shell, Receiver<Event>) {
    let (shell, events) = Shell::new(io::stdout());
    let reader = shell.clone();
    thread::spawn(move || reader.listen(io::stdin().lock()));
    (shell, events)
}

/// Waits until the window is gone, for a page that only says something
pub fn closed(events: &Receiver<Event>) {
    while !matches!(
        events.recv(),
        Ok(Event::Shell(FromShell::Closed(_))) | Err(_)
    ) {}
}

/// Runs in a thread, and `Event::Done(id, …)` has the result. The program ends with its menu: one that has to
/// finish what it does waits for its `Done` after `Closed`
pub fn job<T: Any + Send>(to: &Sender<Event>, id: u64, work: impl FnOnce() -> T + Send + 'static) {
    let to = to.clone();
    thread::spawn(move || {
        let _ = to.send(Event::Done(id, Box::new(work())));
    });
}

/// The result of a job. It is an error in the program if the job returns another type
pub fn take<T: Any>(result: Box<dyn Any + Send>) -> T {
    *result
        .downcast()
        .unwrap_or_else(|_| panic!("this job does not return {}", std::any::type_name::<T>()))
}

/// `Event::Tick` again and again, for as long as the menu runs
pub fn tick(to: &Sender<Event>, every: Duration) {
    let to = to.clone();
    thread::spawn(move || {
        loop {
            thread::sleep(every);
            if to.send(Event::Tick).is_err() {
                break;
            }
        }
    });
}

/// One request at a time and always the last value, for something that changes faster than it can be sent.
/// Dropping it waits until the last value is through, so it belongs outside of the loop of the menu
pub struct Latest<T> {
    slot: Arc<(Mutex<Slot<T>>, Condvar)>,
    worker: Option<JoinHandle<()>>,
}
struct Slot<T> {
    next: Option<T>,
    ended: bool,
}

impl<T: Send + 'static> Latest<T> {
    pub fn new(mut work: impl FnMut(T) + Send + 'static) -> Self {
        let slot = Arc::new((
            Mutex::new(Slot {
                next: None,
                ended: false,
            }),
            Condvar::new(),
        ));
        let shared = slot.clone();
        let worker = thread::spawn(move || {
            loop {
                let mut slot = lock(&shared.0);
                while slot.next.is_none() && !slot.ended {
                    slot = shared
                        .1
                        .wait(slot)
                        .unwrap_or_else(|broken| broken.into_inner())
                }
                let Some(value) = slot.next.take() else { break };
                drop(slot);
                work(value);
            }
        });
        Self {
            slot,
            worker: Some(worker),
        }
    }
    /// Instead of the one that still waits, if there is one
    pub fn push(&self, value: T) {
        lock(&self.slot.0).next = Some(value);
        self.slot.1.notify_one();
    }
}
impl<T> Drop for Latest<T> {
    fn drop(&mut self) {
        lock(&self.slot.0).ended = true;
        self.slot.1.notify_one();
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// What was written, and what the shell says as lines
    fn window() -> (Shell, Receiver<Event>, Arc<Mutex<Vec<u8>>>) {
        struct Out(Arc<Mutex<Vec<u8>>>);
        impl Write for Out {
            fn write(&mut self, data: &[u8]) -> io::Result<usize> {
                lock(&self.0).extend(data);
                Ok(data.len())
            }
            fn flush(&mut self) -> io::Result<()> {
                Ok(())
            }
        }
        let written = Arc::new(Mutex::default());
        let (shell, events) = Shell::new(Out(written.clone()));
        (shell, events, written)
    }
    fn lines(written: &Mutex<Vec<u8>>) -> Vec<String> {
        String::from_utf8(lock(written).clone())
            .unwrap()
            .lines()
            .map(String::from)
            .collect()
    }

    #[test]
    fn one_line_for_each_message() {
        let (shell, _events, written) = window();
        shell.view(View {
            id: "main".into(),
            ..Default::default()
        });
        shell.row(Row::new("a", "two\nlines"));
        shell.set(vec![]);
        shell.note("Copied");
        shell.error("");
        assert_eq!(
            lines(&written),
            [
                r#"{"view":{"id":"main"}}"#,
                r#"{"row":{"id":"a","title":"two\nlines"}}"#,
                r#"{"set":[]}"#,
                r#"{"note":{"text":"Copied"}}"#,
                r#"{"error":{}}"#
            ]
        );
    }

    #[test]
    fn many_rows_stay_below_the_limit_of_a_line() {
        let (shell, _events, written) = window();
        let rows = |n: usize| {
            (0..n)
                .map(|i| Row::new(i.to_string(), "x".repeat(1000)))
                .collect::<Vec<_>>()
        };
        shell.set(rows(1200));
        shell.rows(rows(10));
        shell.rows(vec![]);
        let lines = lines(&written);
        assert_eq!(
            lines.iter().map(|l| &l[..6]).collect::<Vec<_>>(),
            [r#"{"set""#, r#"{"rows"#, r#"{"rows"#, r#"{"rows"#]
        );
        assert!(
            lines
                .iter()
                .all(|l| l.len() < wayland_shell_protocol::MAX_LINE)
        );
    }

    #[test]
    fn nothing_after_the_window_is_closed() {
        let (shell, events, written) = window();
        shell.listen(&b"{\"opened\":{\"v\":1}}\nnoise\n{\"future\":{}}\n{\"closed\":{\"reason\":\"picked\"}}\n{\"back\":{}}\n"[..]);
        assert!(matches!(
            events.recv(),
            Ok(Event::Shell(FromShell::Opened(_)))
        ));
        assert!(matches!(
            events.recv(),
            Ok(Event::Shell(FromShell::Closed(Closed {
                reason: Reason::Picked
            })))
        ));
        assert!(events.try_recv().is_err());
        assert!(!shell.error("too late"));
        assert!(lines(&written).is_empty());
    }

    #[test]
    fn a_window_that_takes_nothing_more_is_closed_once() {
        struct Broken;
        impl Write for Broken {
            fn write(&mut self, _: &[u8]) -> io::Result<usize> {
                Err(io::ErrorKind::BrokenPipe.into())
            }
            fn flush(&mut self) -> io::Result<()> {
                Ok(())
            }
        }
        for input in [&b""[..], b"{\"closed\":{\"reason\":\"cancelled\"}}\n"] {
            let (shell, events) = Shell::new(Broken);
            assert!(!shell.note("Nobody reads it"));
            shell.listen(input);
            closed(&events);
            assert!(events.try_recv().is_err());
        }
    }

    #[test]
    fn a_shell_that_ends_closes_the_window() {
        let (shell, events, _) = window();
        shell.listen(&b""[..]);
        closed(&events);
        assert!(shell.is_closed());
    }

    #[test]
    fn jobs_and_ticks_are_events() {
        let (shell, events, _) = window();
        job(&shell.events(), 7, || "found".to_string());
        let Ok(Event::Done(7, result)) = events.recv() else {
            panic!("no result")
        };
        assert_eq!(take::<String>(result), "found");
        tick(&shell.events(), Duration::from_millis(1));
        assert!(matches!(events.recv(), Ok(Event::Tick)));
        assert!(matches!(events.recv(), Ok(Event::Tick)));
    }

    #[test]
    fn latest_skips_what_is_outdated_but_not_the_last() {
        let (begun, first) = channel();
        let (go, gate) = channel();
        let sent = Arc::new(Mutex::new(vec![]));
        let seen = sent.clone();
        let latest = Latest::new(move |value: u32| {
            lock(&seen).push(value);
            if value == 1 {
                begun.send(()).unwrap();
                gate.recv().unwrap();
            }
        });
        latest.push(1);
        first.recv().unwrap();
        for value in 2..=50 {
            latest.push(value)
        }
        go.send(()).unwrap();
        drop(latest);
        assert_eq!(*lock(&sent), [1, 50]);
    }
}
