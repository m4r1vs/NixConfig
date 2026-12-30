//! Other programs, never without a time limit
use std::{
    ffi::OsStr, fmt, io::{self, Read, Write}, os::unix::process::{CommandExt, ExitStatusExt}, process::{Child, Command, ExitStatus, Stdio},
    sync::{Arc, Condvar, Mutex, mpsc::{Receiver, RecvTimeoutError, channel}}, thread, time::Duration,
};

// Of the C library, which the standard library is linked with anyway
unsafe extern "C" {
    fn kill(pid: i32, signal: i32) -> i32;
    fn setsid() -> i32;
}
const SIGKILL: i32 = 9;

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Output { pub stdout: String, pub stderr: String }

#[derive(Debug, Clone, PartialEq)]
pub enum RunError {
    /// There is no such program
    Missing,
    Timeout,
    /// `code` as a shell has it: 128 and the signal if one ended it
    Failed { code: i32, stdout: String, stderr: String },
}
impl RunError {
    /// One of our own
    pub fn new(text: impl Into<String>) -> Self { Self::Failed { code: 0, stdout: String::new(), stderr: text.into() } }
}
/// For the window: the first line of its errors, or of its output, as some programs write them there. Better words need to
/// know what the program was for
impl fmt::Display for RunError {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        match self {
            Self::Missing => f.write_str("The program for it is missing"),
            Self::Timeout => f.write_str("There was no answer in time"),
            Self::Failed { code, stdout, stderr } => match stderr.lines().chain(stdout.lines()).map(str::trim).find(|line| !line.is_empty()) {
                Some(line) => f.write_str(line),
                None => write!(f, "It failed with code {code}"),
            },
        }
    }
}
impl From<io::Error> for RunError {
    fn from(error: io::Error) -> Self {
        match error.kind() {
            io::ErrorKind::NotFound | io::ErrorKind::PermissionDenied => Self::Missing,
            _ => Self::Failed { code: 126, stdout: String::new(), stderr: error.to_string() },
        }
    }
}

/// A command from the settings with more arguments
pub fn argv<A: AsRef<str>>(command: &[String], more: impl IntoIterator<Item = A>) -> Vec<String> {
    command.iter().cloned().chain(more.into_iter().map(|a| a.as_ref().into())).collect()
}

fn command<A: AsRef<OsStr>>(argv: &[A]) -> Result<Command, RunError> {
    let (program, args) = argv.split_first().ok_or(RunError::Missing)?;
    let mut command = Command::new(program);
    // Never our own input, that is the shell
    command.args(args).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    Ok(command)
}

fn check(status: ExitStatus, output: Output) -> Result<Output, RunError> {
    if status.success() { return Ok(output) }
    Err(RunError::Failed { code: status.code().unwrap_or_else(|| 128 + status.signal().unwrap_or(0)), stdout: output.stdout, stderr: output.stderr })
}

/// How many `run` are waiting for their program
static RUNNING: (Mutex<usize>, Condvar) = (Mutex::new(0), Condvar::new());
struct Running;
impl Running {
    fn change(change: impl FnOnce(&mut usize)) {
        change(&mut RUNNING.0.lock().unwrap_or_else(|broken| broken.into_inner()));
        RUNNING.1.notify_all();
    }
    fn new() -> Self { Self::change(|running| *running += 1); Self }
}
impl Drop for Running { fn drop(&mut self) { Self::change(|running| *running -= 1) } }

/// Waits until no program of `run` is left. Its limit is a thread of ours, so one that hangs would never end if we
/// ended before it
pub fn finish() {
    let running = RUNNING.0.lock().unwrap_or_else(|broken| broken.into_inner());
    drop(RUNNING.1.wait_while(running, |running| *running > 0));
}

/// Waits in a thread, as the standard library cannot wait with a limit
fn wait(mut child: Child) -> Receiver<io::Result<ExitStatus>> {
    let (done, waited) = channel();
    thread::spawn(move || done.send(child.wait()));
    waited
}

/// Until it ends, but not longer than `limit`: then it is killed with everything it has started
pub fn run<A: AsRef<OsStr>>(argv: &[A], stdin: Option<&[u8]>, limit: Duration) -> Result<Output, RunError> {
    let mut command = command(argv)?;
    if stdin.is_some() { command.stdin(Stdio::piped()); }
    let _running = Running::new();
    let mut child = command.stdout(Stdio::piped()).stderr(Stdio::piped()).process_group(0).spawn()?;
    let group = child.id() as i32;
    let (stdout, stderr) = (Pipe::read(child.stdout.take()), Pipe::read(child.stderr.take()));
    if let (Some(data), Some(mut pipe)) = (stdin, child.stdin.take()) {
        let data = data.to_vec();
        thread::spawn(move || { let _ = pipe.write_all(&data); });
    }
    let waited = wait(child);
    let Ok(status) = waited.recv_timeout(limit) else {
        // SAFETY: only sends a signal. The thread has not seen its end, so the number is still its own
        unsafe { kill(-group, SIGKILL) };
        let _ = waited.recv_timeout(Duration::from_secs(1));
        return Err(RunError::Timeout);
    };
    check(status?, Output { stdout: stdout.text(), stderr: stderr.text() })
}

/// What comes out of a program, read all the time so that it never waits for us
struct Pipe { data: Arc<Mutex<Vec<u8>>>, end: Receiver<()> }
impl Pipe {
    fn read(from: Option<impl Read + Send + 'static>) -> Self {
        let (data, (ended, end)) = (Arc::new(Mutex::new(vec![])), channel());
        let shared: Arc<Mutex<Vec<u8>>> = data.clone();
        thread::spawn(move || {
            let _ended = ended;
            let (mut from, mut buffer) = (from?, vec![0; 1 << 16]);
            while let Ok(n @ 1..) = from.read(&mut buffer) { shared.lock().ok()?.extend_from_slice(&buffer[..n]) }
            Some(())
        });
        Self { data, end }
    }
    /// After the program ended. One that leaves something in the background, as wl-copy does, leaves its pipes
    /// open, so this is over when nothing more comes
    fn text(self) -> String {
        let mut before = usize::MAX;
        while self.end.recv_timeout(Duration::from_millis(50)) == Err(RecvTimeoutError::Timeout) {
            let now = self.data.lock().map_or(0, |data| data.len());
            if now == before { break }
            before = now;
        }
        String::from_utf8_lossy(&self.data.lock().map(|data| data.clone()).unwrap_or_default()).into_owned()
    }
}

/// For what has to outlive the menu, such as a window
pub fn detached<A: AsRef<OsStr>>(argv: &[A]) -> Result<(), RunError> { detached_for(argv, Duration::ZERO) }

/// As `detached`, but a failure within this time is an error. It is not killed if it takes longer
pub fn detached_for<A: AsRef<OsStr>>(argv: &[A], time: Duration) -> Result<(), RunError> {
    let mut command = command(argv)?;
    // SAFETY: setsid is one of the functions that are allowed between fork and exec
    unsafe { command.pre_exec(|| { setsid(); Ok(()) }) };
    // The thread also waits if we do not, so that no zombie is left
    let waited = wait(command.spawn()?);
    match waited.recv_timeout(time) {
        Ok(status) if !time.is_zero() => check(status?, Output::default()).map(drop),
        _ => Ok(()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::common::test::{fakes, isolated};
    use std::{path::Path, time::Instant};

    const LIMIT: Duration = Duration::from_secs(5);
    fn sh(script: &str, stdin: Option<&[u8]>, limit: Duration) -> Result<Output, RunError> { isolated(); run(&["/bin/sh", "-c", script], stdin, limit) }

    #[test]
    fn output_input_and_arguments() {
        assert_eq!(sh("cat; echo ä >&2", Some("in\nput".as_bytes()), LIMIT), Ok(Output { stdout: "in\nput".into(), stderr: "ä\n".into() }));
        assert_eq!(run(&["/bin/sh", "-c", r#"printf '%s|' "$@""#, "-", "a b", "$HOME", "'"], None, LIMIT).unwrap().stdout, "a b|$HOME|'|");
        // Without an input of its own it must not read that of the menu
        assert_eq!(sh("cat", None, LIMIT).unwrap().stdout, "");
        // More than a pipe holds, in both directions, and an input that nobody reads
        let much = vec![b'x'; 1 << 20];
        assert_eq!(sh("cat", Some(&much), LIMIT).unwrap().stdout.len(), much.len());
        assert_eq!(sh("true", Some(&much), LIMIT), Ok(Output::default()));
    }

    #[test]
    fn failures() {
        // qemu, which runs the tests of another processor, cannot tell the parent that there was nothing to start
        let emulated = |error: &RunError| cfg!(not(target_arch = "x86_64")) && matches!(error, RunError::Failed { code: 127, .. });
        assert!(run(&["/nowhere/at-all"], None, LIMIT).is_err_and(|error| error == RunError::Missing || emulated(&error)));
        assert_eq!(run::<&str>(&[], None, LIMIT), Err(RunError::Missing));
        let failed = sh("echo half; echo no such device >&2; exit 3", None, LIMIT).unwrap_err();
        assert_eq!(failed, RunError::Failed { code: 3, stdout: "half\n".into(), stderr: "no such device\n".into() });
        assert_eq!(failed.to_string(), "no such device");
        assert_eq!(sh("echo; echo no such device; exit 1", None, LIMIT).unwrap_err().to_string(), "no such device");
        assert_eq!(sh("kill -TERM $$", None, LIMIT).unwrap_err().to_string(), "It failed with code 143");
    }

    #[test]
    fn a_limit_ends_the_children_too() {
        let fakes = fakes();
        let mark = fakes.dir().join("late");
        let start = Instant::now();
        assert_eq!(sh(&format!("(sleep 1; echo > {}) & wait", mark.display()), None, Duration::from_millis(100)), Err(RunError::Timeout));
        assert!(start.elapsed() < Duration::from_millis(900));
        thread::sleep(Duration::from_millis(1200));
        assert!(!Path::new(&mark).exists());
    }

    #[test]
    fn one_that_hangs_is_waited_for_at_the_end() {
        let fakes = fakes();
        let begun = fakes.dir().join("begun");
        let script = format!("echo > {}; exec sleep 60", begun.display());
        let hangs = thread::spawn(move || sh(&script, None, Duration::from_millis(400)));
        while !begun.exists() { thread::sleep(Duration::from_millis(5)) }
        finish();
        // It has nothing left to do but to return
        let start = Instant::now();
        assert_eq!(hangs.join().unwrap(), Err(RunError::Timeout));
        assert!(start.elapsed() < Duration::from_millis(100));
    }

    #[test]
    fn something_in_the_background_does_not_hold_it_up() {
        let start = Instant::now();
        assert_eq!(sh("sleep 3 & echo copied", None, LIMIT).unwrap().stdout, "copied\n");
        assert!(start.elapsed() < Duration::from_secs(2));
    }

    #[test]
    fn detached_programs() {
        isolated();
        let fakes = fakes();
        let mark = fakes.dir().join("mark");
        // A session of its own: its number is that of the process
        detached(&["/bin/sh", "-c", r#"read -r pid _ _ _ _ session _ < /proc/$$/stat; sleep 0.1; [ "$pid" = "$session" ] && echo ok > "$0.new" && mv "$0.new" "$0""#, mark.to_str().unwrap()]).unwrap();
        let start = Instant::now();
        while !mark.exists() { assert!(start.elapsed() < LIMIT); thread::sleep(Duration::from_millis(10)) }
        assert_eq!(detached(&["/nowhere/at-all"]), Err(RunError::Missing));
        assert_eq!(detached_for(&["/bin/sh", "-c", "exit 4"], LIMIT), Err(RunError::Failed { code: 4, stdout: String::new(), stderr: String::new() }));
        assert_eq!(detached_for(&["/bin/sh", "-c", "sleep 1; exit 4"], Duration::from_millis(50)), Ok(()));
    }
}
