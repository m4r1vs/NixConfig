//! What all menus need: the shell, programs with time limits, notifications, HTTP, the clipboard.
//!
//! A menu is one loop over its events, and nothing in it may block: what takes longer than a frame runs
//! in a `job` and comes back as `Event::Done`.
use serde::de::DeserializeOwned;
use std::{env, path::Path, process::ExitCode, sync::mpsc::Receiver};
use wayland_shell_protocol::{Icon, Row, View};

pub mod clip;
pub mod http;
pub mod notify;
pub mod run;
pub mod settings;
pub mod shell;
pub mod test;
pub mod text;

/// For the files of the menus
pub mod prelude {
    pub use super::{
        notify::{Notice, Urgency},
        run::RunError,
        settings::Common,
        shell::{Event, Latest, Shell, job, take, tick},
    };
    pub use serde::Deserialize;
    pub use std::{sync::mpsc::{Receiver, Sender}, time::Duration};
    pub use wayland_shell_protocol::{
        Accent, Action, Body, Closed, FromShell, Icon, Input, Layout, Other, Pick, Reason, Row, Search, Size, Sort, State, Text, Update, View, When, Width,
    };
}

/// A row for an action, without a hint if that is empty
pub fn row(id: &str, icon: &str, title: &str, hint: &str) -> Row {
    Row { icon: Icon::name(icon), hint: Some(hint.into()).filter(|hint: &String| !hint.is_empty()), ..Row::new(id, title) }
}

/// The `run` of a menu
pub type Run<S> = fn(shell::Shell, Receiver<shell::Event>, S, Vec<String>);

/// Starts a menu with the settings in this file
pub fn open<S: DeserializeOwned>(run: Run<S>, file: &Path, args: Vec<String>) -> ExitCode {
    let settings = settings::read::<S>(file).and_then(|settings| Ok((settings, settings::read::<settings::Common>(file)?)));
    if let Ok((_, common)) = &settings && env::var_os("LC_ALL").is_none() && env::var_os("LANG").is_none() {
        // SAFETY: there is no other thread yet
        unsafe { env::set_var("LC_ALL", &common.locale) }
    }
    let (shell, events) = shell::start();
    match settings {
        Ok((settings, _)) => {
            run(shell, events, settings, args);
            run::finish();
            ExitCode::SUCCESS
        }
        Err(error) => {
            shell.view(View { id: "main".into(), ..Default::default() });
            shell.error(format!("The settings of this menu are broken: {error}"));
            shell::closed(&events);
            ExitCode::FAILURE
        }
    }
}
