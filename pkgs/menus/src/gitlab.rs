//! Merge requests that are waiting for someone
//!
//! Not written yet, see common::stub
use crate::common::{prelude::*, stub};

#[derive(Deserialize)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
}

pub fn run(shell: Shell, events: Receiver<Event>, _settings: Settings, _args: Vec<String>) { stub(shell, events) }
