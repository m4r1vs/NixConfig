//! The menus of wayland-shell that depend on NixConfig, in one program: `menus NAME SETTINGS.json [ARG…]`.
//!
//! The shell starts it when a menu opens and talks to it over its input and output, see docs/PROTOCOL.md
//! there. home-manager/modules/menus registers them and writes the settings. Each menu is a file with
//! `pub struct Settings`, `pub fn run`, a feature of its name and tests in `tests/`. What they share is in
//! `common`.
//!
//! Tests only run where they cannot reach the session, the network or real devices:
//!
//! ```text
//! ln -s ~/Projects/marius-wayland-shell shell
//! nix develop ./shell -c bash -c 'cargo test --no-run && test/isolated.sh cargo test --offline'
//! ```
use std::{path::Path, process::ExitCode};

pub mod common;

macro_rules! menus { ($($name:tt $module:ident)*) => {
    $(#[cfg(feature = $name)] pub mod $module;)*

    /// Until the window is closed and the work of the menu is done. `None` if there is no such menu
    #[cfg_attr(not(any($(feature = $name),*)), allow(unused_variables))]
    pub fn open(name: &str, settings: &Path, args: Vec<String>) -> Option<ExitCode> {
        match name {
            $(#[cfg(feature = $name)] $name => Some(common::open($module::run, settings, args)),)*
            _ => None,
        }
    }
} }

menus! {
    "powermode" powermode
    "nightlight" nightlight
    "wallpaper" wallpaper
    "obsidian" obsidian
    "lights" lights
    "gitlab" gitlab
    "pins" pins
    "calc" calc
    "translate" translate
    "buds" buds
}
