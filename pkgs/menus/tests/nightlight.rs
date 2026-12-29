#![cfg(feature = "nightlight")]
use menus::{nightlight::*, common::test::{Menu, fakes}};
use wayland_shell_protocol::ToShell;

#[test]
fn opens_at_once_and_ends_with_its_window() {
    let fakes = fakes();
    let mut menu = Menu::start(run, fakes.settings::<Settings>(serde_json::json!({})));
    menu.until("the first page", |message| matches!(message, ToShell::View(_)));
    menu.end();
}
