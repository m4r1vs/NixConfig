//! Small files that a menu keeps, such as recently used languages or battery drain history.
//! Only on this machine, and readable only by the user (`0600` inside a `0700` directory).
use serde::{Serialize, de::DeserializeOwned};
use std::{
    fs,
    io::Write,
    os::unix::fs::{DirBuilderExt, OpenOptionsExt},
    path::Path,
};

/// The default if there is none, or if it is damaged
pub fn read<T: DeserializeOwned + Default>(file: &Path) -> T {
    fs::read(file)
        .ok()
        .and_then(|text| serde_json::from_slice(&text).ok())
        .unwrap_or_default()
}

pub fn write<T: Serialize>(file: &Path, value: &T) -> std::io::Result<()> {
    if let Some(dir) = file.parent() {
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(dir)?
    }
    let new = file.with_extension(format!("{}.new", std::process::id()));
    let mut to = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&new)?;
    to.write_all(&serde_json::to_vec(value)?)?;
    to.sync_all()?;
    fs::rename(&new, file)
}
