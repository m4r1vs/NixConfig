//! The file that Nix writes for a menu: what is common to all, and what only this one needs. It is in the
//! Nix store, so it only has paths of secrets
use super::run::{self, RunError};
use serde::{Deserialize, de::DeserializeOwned};
use std::{env, fs, path::{Path, PathBuf}, time::Duration};

/// The same in every file, from home-manager/modules/menus/lib.nix. A menu has it in its own settings:
///
/// ```
/// #[derive(serde::Deserialize)]
/// pub struct Settings {
///     #[serde(flatten)]
///     pub common: menus::common::settings::Common,
///     pub powermode: String,
///     /// `null` in the file: this host does not have it
///     pub hey_computer: Option<String>,
/// }
/// ```
#[derive(Deserialize, Clone, Debug)]
pub struct Common {
    /// Takes the arguments of `notify-send`
    pub notify: Vec<String>,
    /// `None` if sounds are off
    pub sound: Option<Vec<String>>,
    /// Copies its input
    pub copy: Vec<String>,
    /// Prints the clipboard
    pub clipboard: Vec<String>,
    /// Pastes it into the window with the focus
    pub paste: Vec<String>,
    /// Opens a file or a link
    pub open: Vec<String>,
    pub curl: String,
    /// Tells the bar that Computer has something new
    pub waybar_signal: Vec<String>,
    pub locale: String,
    pub config_home: PathBuf,
    pub cache_home: PathBuf,
    pub runtime_dir: Option<PathBuf>,
}

impl Common {
    /// For files that are gone after a restart
    pub fn runtime(&self) -> PathBuf {
        self.runtime_dir.clone().or_else(|| env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from)).unwrap_or_else(env::temp_dir)
    }
    /// The sound of something copied
    pub fn play(&self) {
        if let Some(sound) = &self.sound { let _ = run::detached(sound); }
    }
    pub fn signal_bar(&self) { let _ = run::detached(&self.waybar_signal); }
    /// Opens a file or a link. It waits a moment for a failure, so it belongs into a `job`
    pub fn open(&self, what: &str) -> Result<(), RunError> { run::detached_for(&run::argv(&self.open, [what]), Duration::from_secs(2)) }
}

/// The file of argument 2
pub fn load<T: DeserializeOwned>() -> Result<T, String> { read(Path::new(&env::args_os().nth(2).ok_or("no file")?)) }

pub fn read<T: DeserializeOwned>(file: &Path) -> Result<T, String> {
    let text = fs::read(file).map_err(|error| format!("{}: {error}", file.display()))?;
    serde_json::from_slice(&text).map_err(|error| error.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::common::test::fakes;

    #[derive(Deserialize)]
    struct Settings {
        #[serde(flatten)]
        common: Common,
        powermode: String,
        hey_computer: Option<String>,
    }

    #[test]
    fn common_settings_are_part_of_those_of_a_menu() {
        let fakes = fakes();
        let settings: Settings = fakes.settings(serde_json::json!({"powermode": "/bin/powermode", "hey_computer": null, "sound": null}));
        assert_eq!((settings.powermode.as_str(), settings.hey_computer), ("/bin/powermode", None));
        assert_eq!((settings.common.sound, settings.common.runtime_dir), (None, Some(fakes.dir().join("runtime"))));
    }

    #[test]
    fn a_broken_file_says_what_is_wrong() {
        let fakes = fakes();
        let file = fakes.dir().join("settings.json");
        assert!(read::<Common>(&file).unwrap_err().contains("settings.json"));
        fs::write(&file, r#"{"notify": []}"#).unwrap();
        assert!(read::<Common>(&file).unwrap_err().starts_with("missing field `copy`"));
    }
}
