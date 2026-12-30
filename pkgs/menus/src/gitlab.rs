//! Open merge requests that are assigned to the user or wait for their review, live pipeline
//! stages and jobs beside the list, and actions to take on one.
//!
//! The list is searched here, by whole words. The shell also takes a title that only has the
//! letters somewhere, and a long one has those of many words.
use crate::common::{
    clip, http, notify,
    pipeline::{Pipeline, Server},
    prelude::*,
    run,
    text::{clean, cut, fits},
};
use serde_json::Value;
use std::{
    collections::{BTreeMap, HashMap},
    fs,
    sync::{Arc, Condvar, Mutex},
};

#[derive(Deserialize)]
pub struct Settings {
    #[serde(flatten)]
    pub common: Common,
    pub url: String,
    pub username: String,
    /// Has the token, which is nowhere else
    pub token_file: String,
    /// What the names of all projects begin with, so it is not worth showing
    #[serde(default)]
    pub project_prefix: String,
    /// `None` without Computer, then there is no review and no diagnosis
    pub ask: Option<Ask>,
}
/// The texts have names in them that are replaced, see `Mr::fill`
#[derive(Deserialize)]
pub struct Ask {
    pub hey_computer: String,
    pub review: String,
    pub diagnose: String,
}

const ASSIGNED: u64 = 1;
const REVIEW: u64 = 2;
const DONE: u64 = 3;
const PIPELINES: u64 = 4;
const JOBS: u64 = 5;
const RETRY: u64 = 6;
const AGAIN: u64 = 7;
const SCOPE: u64 = 8;

/// Refresh interval while any pipeline is running/waiting, and when idle
const SOON: Duration = Duration::from_secs(3);
const LATER: Duration = Duration::from_secs(30);

/// Cancellation gate closed when the window closes so polling stops immediately
#[derive(Clone, Default)]
struct Gate(Arc<(Mutex<bool>, Condvar)>);

impl Gate {
    fn open(&self) -> bool {
        !*self.0.0.lock().unwrap_or_else(|e| e.into_inner())
    }
    fn close(&self) {
        *self.0.0.lock().unwrap_or_else(|e| e.into_inner()) = true;
        self.0.1.notify_all();
    }
    /// Sleeps up to `after` unless closed early. Returns `true` if still open.
    fn wait(&self, after: Duration) -> bool {
        if after.is_zero() {
            return self.open();
        }
        let guard = self.0.0.lock().unwrap_or_else(|e| e.into_inner());
        let (guard, _) = self
            .0
            .1
            .wait_timeout_while(guard, after, |closed| !*closed)
            .unwrap_or_else(|e| e.into_inner());
        !*guard
    }
}

/// What GitLab says about one
#[derive(Deserialize, Default)]
#[serde(default)]
struct Answer {
    iid: u64,
    project_id: u64,
    title: Option<String>,
    web_url: Option<String>,
    source_branch: Option<String>,
    target_branch: Option<String>,
    sha: Option<String>,
    draft: Option<bool>,
    work_in_progress: Option<bool>,
    references: References,
    author: Author,
}
#[derive(Deserialize, Default)]
#[serde(default)]
struct References {
    full: Option<String>,
}
#[derive(Deserialize, Default)]
#[serde(default)]
struct Author {
    username: Option<String>,
}

#[derive(Clone, Debug)]
struct Mr {
    iid: u64,
    project_id: u64,
    /// `group/project`, and only its last part
    path: String,
    project: String,
    title: String,
    url: String,
    branch: String,
    target: String,
    sha: String,
    author: String,
    draft: bool,
    /// Else it is only assigned to the user
    review: bool,
}

/// The name of a branch as one word of a shell. Git allows `;`, `$` and quotes in it, and the prompts have commands
/// with it that Computer runs. What people really use stays as it is
fn word(branch: &str) -> String {
    let plain = |c: char| c.is_alphanumeric() || "/._-+@".contains(c);
    if branch.chars().all(plain) {
        branch.into()
    } else {
        format!("'{}'", branch.replace('\'', r"'\''"))
    }
}

impl Mr {
    fn new(answer: Answer, review: bool, prefix: &str) -> Option<Self> {
        // Other people write these. Without line breaks nobody can add lines to a prompt
        let clean = |text: Option<String>| clean(&text.unwrap_or_default());
        let url = clean(answer.web_url);
        if !url.starts_with("https://") && !url.starts_with("http://") {
            return None;
        }
        let full = clean(answer.references.full);
        // Without the number, `group/project!12`
        let path = full
            .rsplit_once('!')
            .filter(|(_, number)| !number.is_empty() && number.bytes().all(|b| b.is_ascii_digit()))
            .map_or(full.as_str(), |(path, _)| path);
        let name = path.rsplit('/').next().unwrap_or_default();
        Some(Self {
            iid: answer.iid,
            project_id: answer.project_id,
            project: name.strip_prefix(prefix).unwrap_or(name).into(),
            path: path.into(),
            title: clean(answer.title),
            url,
            branch: clean(answer.source_branch),
            target: clean(answer.target_branch),
            sha: clean(answer.sha),
            author: clean(answer.author.username),
            draft: answer.draft.or(answer.work_in_progress).unwrap_or(false),
            review,
        })
    }
    fn name(&self) -> String {
        format!("!{} {}", self.iid, self.title)
    }
    fn place(&self, project: &str) -> String {
        [project, &self.branch]
            .into_iter()
            .filter(|part| !part.is_empty())
            .collect::<Vec<_>>()
            .join("  ·  ")
    }
    fn icon(&self) -> Option<Icon> {
        Icon::name(if self.review { "review" } else { "assigned" })
    }
    fn row(&self) -> Row {
        Row {
            subtitle: Some(self.place(&cut(&self.project, 15))),
            keywords: Some(format!("{} {}", self.project, self.branch)),
            icon: self.icon(),
            hint: self.draft.then(|| "Draft".into()),
            state: if self.draft {
                vec![State::Quiet]
            } else if self.review {
                vec![State::Active]
            } else {
                vec![]
            },
            ..Row::new(&self.url, self.name())
        }
    }
    /// A prompt with what is known about this one. In one go, so that a title with `{sha}` in it stays as it is
    fn fill(&self, prompt: &str) -> String {
        let (mut text, mut rest) = (String::new(), prompt);
        while let Some(at) = rest.find('{') {
            text.push_str(&rest[..at]);
            rest = &rest[at..];
            let value = rest
                .split_once('}')
                .and_then(|(name, after)| Some((self.value(&name[1..])?, after)));
            match value {
                Some((value, after)) => {
                    text.push_str(&value);
                    rest = after;
                }
                None => {
                    text.push('{');
                    rest = &rest[1..];
                }
            }
        }
        text + rest
    }
    fn value(&self, name: &str) -> Option<String> {
        Some(match name {
            "iid" => self.iid.to_string(),
            "project" => if self.path.is_empty() {
                &self.project
            } else {
                &self.path
            }
            .clone(),
            "project_path" => self.path.clone(),
            "project_id" => self.project_id.to_string(),
            "title" => self.title.clone(),
            "url" => self.url.clone(),
            "source_branch" => word(&self.branch),
            "target_branch" => word(&self.target),
            "sha" => self.sha.clone(),
            "draft" => self.draft.to_string(),
            "author" => self.author.clone(),
            _ => return None,
        })
    }
}

/// Why not all are there. The last one says the most
#[derive(Clone, Debug, PartialEq, PartialOrd, Eq, Ord)]
enum Problem {
    Unreachable,
    Refused,
    NoToken(String),
}
impl Problem {
    fn text(&self) -> &str {
        match self {
            Self::Unreachable => "GitLab is not reachable",
            Self::Refused => "GitLab does not accept the token",
            Self::NoToken(text) => text,
        }
    }
}

type Found = (Vec<Mr>, Option<Problem>);

fn token(settings: &Settings) -> Option<String> {
    fs::read_to_string(&settings.token_file)
        .ok()
        .map(|token| token.replace(['\r', '\n'], ""))
        .filter(|token| !token.trim().is_empty())
}

struct JobsFound {
    url: String,
    pipeline: Option<Pipeline>,
    log: Option<(u64, Option<String>)>,
}

/// Pipelines of merge requests, or `None` if GitLab does not answer or the window closed
type Pipelines = Option<Vec<(String, Option<Pipeline>)>>;
fn pipelines(
    settings: &Settings,
    of: &[Mr],
    after: Duration,
    jobs: bool,
    gate: &Gate,
    shell: &Shell,
) -> Pipelines {
    if !gate.wait(after) || shell.is_closed() {
        return None;
    }
    let token = token(settings)?;
    // One without a project path cannot be queried via GraphQL
    let of: Vec<_> = of.iter().filter(|mr| !mr.path.is_empty()).collect();
    if of.is_empty() {
        return Some(vec![]);
    }
    let found = Server {
        common: &settings.common,
        url: &settings.url,
        token: &token,
    }
    .pipelines(
        &of.iter()
            .map(|mr| (mr.path.clone(), mr.iid))
            .collect::<Vec<_>>(),
        jobs,
    )?;
    Some(of.into_iter().map(|mr| mr.url.clone()).zip(found).collect())
}

/// All pages of one of the two lists. If one of them fails, those before it still count
fn fetch(settings: &Settings, review: bool) -> Found {
    let token = match fs::read_to_string(&settings.token_file) {
        Ok(token) => token.replace(['\r', '\n'], ""),
        Err(_) => {
            return (
                vec![],
                Some(Problem::NoToken(format!(
                    "Missing PAT file: {}",
                    settings.token_file
                ))),
            );
        }
    };
    if token.trim().is_empty() {
        return (
            vec![],
            Some(Problem::NoToken("The GitLab token file is empty".into())),
        );
    }
    let who = if review {
        "reviewer_username"
    } else {
        "assignee_username"
    };
    let list = format!(
        "{}/api/v4/merge_requests?state=opened&scope=all&per_page=50&{who}={}",
        settings.url.trim_end_matches('/'),
        http::encode(&settings.username)
    );
    let (mut found, mut page) = (vec![], 1);
    loop {
        let url = if page == 1 {
            list.clone()
        } else {
            format!("{list}&page={page}")
        };
        let reply = match http::get(
            &settings.common,
            http::Request {
                url: &url,
                headers: &[("PRIVATE-TOKEN", &token)],
                ..Default::default()
            },
        ) {
            Ok(reply) if reply.ok() => reply,
            Ok(reply) if matches!(reply.status, 401 | 403) => {
                return (found, Some(Problem::Refused));
            }
            _ => return (found, Some(Problem::Unreachable)),
        };
        let Ok(all) = reply.json::<Vec<Value>>() else {
            return (found, Some(Problem::Unreachable));
        };
        found.extend(all.into_iter().filter_map(|one| {
            Mr::new(
                serde_json::from_value(one).ok()?,
                review,
                &settings.project_prefix,
            )
        }));
        match reply
            .headers
            .get("x-next-page")
            .and_then(|next| next.parse().ok())
        {
            // Always forward, whatever the server says
            Some(next) if next > page => page = next,
            _ => return (found, None),
        }
    }
}

/// How something ended that the user chose
enum Work {
    Copied(&'static str, String, bool),
    Opened(bool),
    Asked {
        url: String,
        said: String,
        result: Result<(), RunError>,
    },
}

struct Gitlab {
    shell: Shell,
    settings: Arc<Settings>,
    gate: Gate,
    /// What each of the two requests has found
    assigned: Option<Found>,
    review: Option<Found>,
    /// By their URL
    all: BTreeMap<String, Mr>,
    /// What is in the field of the list, or was when it was left
    text: String,
    /// The page of this one is shown
    open: Option<String>,
    /// Something was chosen that is not done yet, a row of `open` or of one that was left
    working: Option<&'static str>,
    /// Stage summaries by MR URL; detailed jobs by MR URL
    pipelines: HashMap<String, Option<Pipeline>>,
    jobs: HashMap<String, Pipeline>,
    /// Tail logs by job ID
    logs: HashMap<u64, Option<String>>,
    /// The selected MR URL, and the currently selected row ID on the active view
    selected: Option<String>,
    row: String,
    asking: bool,
    /// Waiting to refresh jobs for a running pipeline
    waiting: bool,
    /// Generation counter for scheduled pipeline refreshes
    turn: u64,
    /// Cached once per session: whether token has `"api"` scope for retrying pipelines
    can_retry: Option<bool>,
    scope_asked: bool,
    retrying: bool,
    /// The MR URL that was retried last
    again: Option<String>,
}

impl Drop for Gitlab {
    fn drop(&mut self) {
        self.gate.close();
    }
}

fn length(seconds: f64) -> String {
    let all = seconds.max(0.0) as u64;
    if all >= 3600 {
        format!("{}:{:02}:{:02}", all / 3600, all / 60 % 60, all % 60)
    } else {
        format!("{}:{:02}", all / 60, all % 60)
    }
}

impl Gitlab {
    fn row(&self, mr: &Mr) -> Row {
        let mut row = mr.row();
        let Some(Some(pipeline)) = self.pipelines.get(&mr.url) else {
            return row;
        };
        row.steps = Self::steps(pipeline);
        row
    }

    fn steps(pipeline: &Pipeline) -> Vec<Step> {
        pipeline
            .stages
            .iter()
            .map(|(name, state)| Step {
                state: *state,
                label: Some(name.clone()),
            })
            .collect()
    }

    /// Checks token scopes ONCE per session so Retry is only shown when `"api"` is granted.
    fn ask_scope(&mut self) {
        if self.scope_asked || self.all.is_empty() || self.shell.is_closed() || !self.gate.open() {
            return;
        }
        self.scope_asked = true;
        let settings = self.settings.clone();
        job(&self.shell.events(), SCOPE, move || {
            token(&settings).is_some_and(|token| {
                Server {
                    common: &settings.common,
                    url: &settings.url,
                    token: &token,
                }
                .can_retry()
            })
        });
    }

    /// Runs failed jobs again immediately (no confirmation prompt). Only shown when the token has
    /// the `"api"` scope. Stays visible afterwards while selected so state feedback is clear.
    fn retry_row(&self, mr: &Mr) -> Option<Row> {
        if self.can_retry != Some(true) {
            return None;
        }
        let pipeline = self
            .pipelines
            .get(&mr.url)
            .and_then(Option::as_ref)
            .or_else(|| self.jobs.get(&mr.url))?;
        let failed = pipeline.state == Progress::Failed;
        let again = self.again.as_ref() == Some(&mr.url);
        (failed || again).then(|| Row {
            icon: Icon::name("refresh"),
            hint: (again && !failed).then(|| "Runs again".into()),
            state: if self.retrying {
                vec![State::Busy]
            } else if failed {
                vec![]
            } else {
                vec![State::Disabled]
            },
            ..Row::new("retry", "Retry Failed Jobs")
        })
    }

    fn ask_pipelines(&mut self, after: Duration) {
        if self.all.is_empty() || self.shell.is_closed() || !self.gate.open() {
            return;
        }
        self.turn += 1;
        let (settings, all, turn, gate, shell) = (
            self.settings.clone(),
            self.all.values().cloned().collect::<Vec<_>>(),
            self.turn,
            self.gate.clone(),
            self.shell.clone(),
        );
        job(&self.shell.events(), PIPELINES, move || {
            (
                turn,
                pipelines(&settings, &all, after, false, &gate, &shell),
            )
        });
    }

    fn got_pipelines(&mut self, (turn, found): (u64, Pipelines)) {
        if self.shell.is_closed() || !self.gate.open() {
            return;
        }
        for (url, new) in found.into_iter().flatten() {
            if self.pipelines.get(&url) == Some(&new) {
                continue;
            }
            // Only send updates for changed pipelines so stage transitions animate cleanly
            if let Some(new) = new.as_ref().filter(|_| self.open.is_none()) {
                self.shell.update(Update {
                    id: url.clone(),
                    steps: Some(Self::steps(new)),
                    ..Default::default()
                });
            }
            let old_retry = self
                .open
                .as_ref()
                .filter(|open| *open == &url)
                .and_then(|_| self.shown())
                .and_then(|mr| self.retry_row(mr));
            self.pipelines.insert(url.clone(), new);
            if self.open.as_ref() == Some(&url)
                && let Some(mr) = self.shown()
                && self.retry_row(mr) != old_retry
            {
                self.actions(mr, false);
            }
            // Keep detailed jobs preview synchronized with list stage state
            if self.selected.as_ref() == Some(&url) {
                self.preview();
                self.ask_jobs();
            }
        }
        // A newer refresh was scheduled in between; let that chain continue
        if turn != self.turn {
            return;
        }
        let running = self
            .pipelines
            .values()
            .flatten()
            .any(|p| matches!(p.state, Progress::Running | Progress::Waiting));
        self.ask_pipelines(if running { SOON } else { LATER });
    }

    /// Jobs of the selected MR. One request at a time so held navigation keys never flood GitLab.
    fn ask_jobs(&mut self) {
        if self.asking || self.shell.is_closed() || !self.gate.open() {
            return;
        }
        let Some(mr) = self
            .selected
            .as_ref()
            .and_then(|url| self.all.get(url))
            .cloned()
        else {
            return;
        };
        self.asking = true;
        let (settings, known, gate, shell) = (
            self.settings.clone(),
            self.logs.keys().copied().collect::<Vec<_>>(),
            self.gate.clone(),
            self.shell.clone(),
        );
        job(&self.shell.events(), JOBS, move || {
            let found = pipelines(
                &settings,
                std::slice::from_ref(&mr),
                Duration::ZERO,
                true,
                &gate,
                &shell,
            )
            .and_then(|mut all| all.pop())
            .and_then(|(_, pipeline)| pipeline);
            // The first failed job is usually the root cause of downstream failures
            let log = found
                .as_ref()
                .and_then(|p| p.jobs.iter().find(|job| job.state == Progress::Failed))
                .filter(|job| !known.contains(&job.id))
                .and_then(|job| {
                    if !gate.open() || shell.is_closed() {
                        return None;
                    }
                    let token = token(&settings)?;
                    Some((
                        job.id,
                        Server {
                            common: &settings.common,
                            url: &settings.url,
                            token: &token,
                        }
                        .log(mr.project_id, job.id),
                    ))
                });
            JobsFound {
                url: mr.url,
                pipeline: found,
                log,
            }
        });
    }

    fn got_jobs(&mut self, found: JobsFound) {
        let JobsFound {
            url,
            pipeline: found,
            log,
        } = found;
        self.asking = false;
        if self.shell.is_closed() || !self.gate.open() {
            return;
        }
        self.logs.extend(log);
        let running = found
            .as_ref()
            .is_some_and(|p| matches!(p.state, Progress::Running | Progress::Waiting));
        if let Some(found) = found {
            self.jobs.insert(url.clone(), found);
        }
        if self.selected.as_ref() != Some(&url) {
            return self.ask_jobs();
        }
        self.preview();
        if running && !std::mem::replace(&mut self.waiting, true) {
            let gate = self.gate.clone();
            job(&self.shell.events(), AGAIN, move || {
                gate.wait(SOON / 2);
            });
        }
    }

    fn select(&mut self, view: &str, id: String) {
        // On an MR actions page, every action row previews the open MR
        let url = if view == "main" {
            Some(id.clone())
        } else {
            self.open.clone()
        };
        let other = std::mem::replace(&mut self.selected, url) != self.selected;
        self.row = id;
        self.preview();
        if other {
            self.ask_jobs();
        }
    }

    fn preview(&self) {
        let Some(mr) = self.selected.as_ref().and_then(|url| self.all.get(url)) else {
            return;
        };
        let pipeline = self
            .jobs
            .get(&mr.url)
            .or(self.pipelines.get(&mr.url).and_then(Option::as_ref));
        let known = self.pipelines.contains_key(&mr.url);
        let fact = |icon: &str, value: String| Fact {
            icon: Icon::name(icon),
            value,
            ..Default::default()
        };
        let mut facts = vec![];
        if mr.review && !mr.author.is_empty() {
            facts.push(fact("account", mr.author.clone()));
        }
        if mr.draft {
            facts.push(fact("edit", "Draft".into()));
        }
        if let Some(pipeline) = pipeline {
            let took = pipeline
                .took
                .map(|took| format!(" in {}", length(took)))
                .unwrap_or_default();
            facts.push(match pipeline.state {
                Progress::Done => fact("check", format!("Passed{took}")),
                Progress::Warning => fact("warning", format!("Passed with warnings{took}")),
                Progress::Failed => fact("failed", format!("Failed{took}")),
                Progress::Manual => fact("start", "Waits for you".into()),
                Progress::Skipped => fact("cancel", "Canceled".into()),
                _ => fact("clock", "Running".into()),
            });
        } else if known {
            facts.push(fact("info", "No pipeline".into()));
        }
        let log = pipeline
            .and_then(|p| p.jobs.iter().find(|job| job.state == Progress::Failed))
            .and_then(|job| self.logs.get(&job.id).cloned().flatten());
        let entries = pipeline
            .map(|p| {
                p.stages
                    .iter()
                    .flat_map(|(stage, state)| {
                        let jobs: Vec<_> =
                            p.jobs.iter().filter(|job| job.stage == *stage).collect();
                        // With a log there is less room; collapse passing/waiting stages
                        let short = log.is_some();
                        let whole = jobs.is_empty()
                            || short
                                && matches!(
                                    state,
                                    Progress::Done | Progress::Skipped | Progress::Waiting
                                );
                        if whole {
                            return vec![Entry {
                                title: stage.clone(),
                                state: *state,
                                hint: (*state == Progress::Skipped).then(|| "Skipped".into()),
                                ..Default::default()
                            }];
                        }
                        jobs.into_iter()
                            .filter(|job| !short || job.state != Progress::Done)
                            .map(|job| Entry {
                                title: job.name.clone(),
                                state: job.state,
                                section: (!short).then(|| stage.clone()),
                                since: job.started.filter(|_| job.state == Progress::Running),
                                hint: match job.state {
                                    Progress::Manual => Some("Manual".into()),
                                    Progress::Skipped => Some("Skipped".into()),
                                    _ => job.took.map(length),
                                },
                            })
                            .collect()
                    })
                    .collect()
            })
            .unwrap_or_default();
        let place = [
            mr.path.replace('/', " / "),
            if mr.target.is_empty() {
                mr.branch.clone()
            } else {
                format!("{} → {}", mr.branch, mr.target)
            },
        ];
        self.shell.preview(Preview {
            id: self.row.clone(),
            caption: Some(
                place
                    .into_iter()
                    .filter(|part| !part.is_empty())
                    .collect::<Vec<_>>()
                    .join("  ·  "),
            ),
            title: Some(mr.name()),
            facts,
            entries,
            text: log,
            mono: true,
            ..Default::default()
        });
    }

    fn retry(&mut self, mr: Mr) {
        if self.can_retry != Some(true) || self.retrying {
            return;
        }
        let Some(pipeline) = self
            .pipelines
            .get(&mr.url)
            .and_then(Option::as_ref)
            .or_else(|| self.jobs.get(&mr.url))
        else {
            return;
        };
        let (settings, id) = (self.settings.clone(), pipeline.id);
        (self.retrying, self.again) = (true, Some(mr.url.clone()));
        self.actions(&mr, false);
        job(&self.shell.events(), RETRY, move || {
            token(&settings).is_some_and(|token| {
                Server {
                    common: &settings.common,
                    url: &settings.url,
                    token: &token,
                }
                .retry(mr.project_id, id)
            })
        });
    }

    fn retried(&mut self, worked: bool) {
        self.retrying = false;
        if !worked {
            self.again = None;
        }
        if let Some(mr) = self.shown() {
            self.actions(mr, false);
        }
        if !worked {
            self.shell.error("Could not retry the pipeline");
            return;
        }
        self.ask_pipelines(Duration::ZERO);
        self.ask_jobs();
    }

    fn load(&self) {
        for (id, review) in [(ASSIGNED, false), (REVIEW, true)] {
            let settings = self.settings.clone();
            job(&self.shell.events(), id, move || fetch(&settings, review));
        }
    }

    /// One where the user is both waits for the review
    fn merge(&mut self) {
        let of = |found: &Option<Found>| {
            found
                .iter()
                .flat_map(|(all, _)| all.clone())
                .collect::<Vec<_>>()
        };
        self.all = of(&self.assigned)
            .into_iter()
            .chain(of(&self.review))
            .map(|mr| (mr.url.clone(), mr))
            .collect();
    }

    /// Those for a text, in the same order
    fn matching(&self, text: &str) -> Vec<Row> {
        self.all
            .values()
            .map(|mr| self.row(mr))
            .filter(|row| fits(row, text))
            .collect()
    }

    /// `back` is the one whose page was left
    fn list(&self, back: Option<String>) {
        let problem = [&self.assigned, &self.review]
            .into_iter()
            .flatten()
            .filter_map(|(_, problem)| problem.as_ref())
            .max();
        let none = self.all.is_empty();
        let page = |busy| View {
            id: "main".into(),
            input: Input::Query,
            sort: Sort::None,
            icon: Icon::name("assigned"),
            placeholder: Some("Search GitLab MRs…".into()),
            select: back.clone(),
            busy,
            preview: true,
            // Not if there only is none for the text
            empty: (none && problem.is_none())
                .then(|| "Nothing assigned to you and no review requested".into()),
            ..Default::default()
        };
        let busy = self.assigned.is_none() || self.review.is_none();
        // First the page if it is another one, but not without `busy` before its rows are there
        self.shell.view(View {
            query: back.is_some().then(|| self.text.clone()),
            ..page(true)
        });
        self.shell.set(self.matching(&self.text));
        if busy {
            return;
        }
        self.shell.view(page(false));
        if let Some(problem) = problem {
            self.shell.error(if none {
                problem.text().into()
            } else {
                format!("Some merge requests are missing: {}", problem.text())
            });
        }
    }

    /// What can be done with one. `new` is without what was typed or selected there the last time.
    /// Keeps `body` alongside `preview: true` so narrow screens (where the preview pane is hidden)
    /// still clearly display which merge request is being acted on.
    fn actions(&self, mr: &Mr, new: bool) {
        self.shell.view(View {
            id: format!("mr:{}", mr.url),
            parent: Some("main".into()),
            search: Search::Title,
            icon: mr.icon(),
            placeholder: Some("Select an Action…".into()),
            busy: self.working.is_some(),
            select: new.then(|| "open".into()),
            query: new.then(String::new),
            preview: true,
            body: Some(Body {
                text: Some(mr.name()),
                detail: Some(mr.place(&mr.project)),
                icon: mr.icon(),
                state: if mr.review && !mr.draft {
                    State::Active
                } else {
                    State::Other
                },
                ..Default::default()
            }),
            ..Default::default()
        });
        let row = |id: &str, icon: &str, title: &str, state: Option<State>| Row {
            icon: Icon::name(icon),
            state: state
                .into_iter()
                .chain((self.working == Some(id)).then_some(State::Busy))
                .collect(),
            ..Row::new(id, title)
        };
        let mut rows = vec![
            row("open", "open", "Open in GitLab", None),
            row("copy-url", "link", "Copy URL", None),
            row("copy-branch", "branch", "Copy Branch", None),
        ];
        rows.extend(self.retry_row(mr));
        if self.settings.ask.is_some() {
            rows.extend([
                row(
                    "review",
                    "review",
                    "Summarize & Review MR",
                    Some(State::Active),
                ),
                row(
                    "diagnose",
                    "diagnose",
                    "Diagnose Failed Pipeline",
                    Some(State::Active),
                ),
            ]);
        }
        self.shell.set(rows);
    }

    fn shown(&self) -> Option<&Mr> {
        self.all.get(self.open.as_ref()?)
    }

    fn act(&mut self, action: &str) {
        let Some(mr) = self.shown().cloned().filter(|_| self.working.is_none()) else {
            return;
        };
        let (settings, events) = (self.settings.clone(), self.shell.events());
        let copy = |what, text: String| {
            job(&events, DONE, move || {
                let worked = clip::copy(&settings.common, &text).is_ok();
                Work::Copied(what, text, worked)
            })
        };
        match (action, &self.settings.ask) {
            ("retry", _) => return self.retry(mr),
            ("open", _) => {
                self.working = Some("open");
                // The browser wants the focus, and may take a moment
                self.shell.close();
                let settings = self.settings.clone();
                return job(&self.shell.events(), DONE, move || {
                    Work::Opened(settings.common.open(&mr.url).is_ok())
                });
            }
            ("copy-url", _) => {
                copy("URL", mr.url.clone());
                self.working = Some("copy-url");
            }
            ("copy-branch", _) => {
                copy("Branch", mr.branch.clone());
                self.working = Some("copy-branch");
            }
            ("review" | "diagnose", Some(ask)) => {
                let (id, doing, prompt) = if action == "review" {
                    ("review", "Reviewing", &ask.review)
                } else {
                    ("diagnose", "Diagnosing CI for", &ask.diagnose)
                };
                self.working = Some(id);
                let said = format!("{doing} !{} ({}): {}", mr.iid, mr.project, mr.title);
                let (program, prompt, url) =
                    (ask.hey_computer.clone(), mr.fill(prompt), mr.url.clone());
                // It returns as soon as the request is accepted. It is read from stdin so it is not in argv
                job(&events, DONE, move || {
                    let result = run::run(
                        &[&program, "ask", "--new", "--source", "typed"],
                        Some(prompt.as_bytes()),
                        Duration::from_secs(15),
                    )
                    .map(drop);
                    Work::Asked { url, said, result }
                });
            }
            _ => return,
        }
        self.actions(&mr, false);
    }

    fn done(&mut self, work: Work) {
        self.working = None;
        let common = &self.settings.common;
        let notice = Notice {
            icon: "nix-mascot-panicked",
            tag: "rofi-gitlab-search",
            ms: 5000,
            transient: true,
            ..Default::default()
        };
        let notify = |failed: &str| {
            notify::send(
                common,
                Notice {
                    title: "GitLab MR search",
                    body: failed,
                    ..notice
                },
            )
        };
        let failed = match work {
            Work::Opened(true) => return,
            // The window is already closing
            Work::Opened(false) => return notify("Could not open the merge request"),
            Work::Copied(what, text, true) => {
                self.shell.close();
                return notify::send(
                    common,
                    Notice {
                        title: &format!("Copied {what}"),
                        body: &text,
                        icon: "nix-mascot-with-clipboard",
                        ..Default::default()
                    },
                );
            }
            Work::Copied(what, _, false) => {
                format!("Could not copy the {}", what.replace("Branch", "branch"))
            }
            Work::Asked {
                url,
                said,
                result: Ok(()),
            } => {
                common.signal_bar();
                notify::send(
                    common,
                    Notice {
                        title: "Hey Computer",
                        body: &said,
                        urgency: Urgency::Low,
                        icon: "nix-mascot-thinking",
                        ms: 3000,
                        ..notice
                    },
                );
                // Not if another one is looked at by now
                if self.open == Some(url) {
                    self.shell.close();
                } else if let Some(mr) = self.shown() {
                    self.actions(mr, false);
                }
                return;
            }
            Work::Asked {
                result: Err(error), ..
            } => format!("Could not ask Computer: {error}"),
        };
        if self.shell.is_closed() {
            return notify(&failed);
        }
        if let Some(mr) = self.shown() {
            self.actions(mr, false);
        }
        self.shell.error(failed);
    }
}

pub fn run(shell: Shell, events: Receiver<Event>, settings: Settings, _args: Vec<String>) {
    let mut gitlab = Gitlab {
        shell,
        settings: Arc::new(settings),
        gate: Gate::default(),
        assigned: None,
        review: None,
        all: BTreeMap::new(),
        text: String::new(),
        open: None,
        working: None,
        pipelines: HashMap::new(),
        jobs: HashMap::new(),
        logs: HashMap::new(),
        selected: None,
        row: String::new(),
        asking: false,
        waiting: false,
        turn: 0,
        can_retry: None,
        scope_asked: false,
        retrying: false,
        again: None,
    };
    gitlab.load();
    gitlab.list(None);
    loop {
        // What was chosen is still done, and may have to say that it failed. That the window is gone is known before its last
        // Enter was read, so this looks at the queue afterwards
        let closed = gitlab.shell.is_closed();
        let event = match events.try_recv() {
            Ok(event) => event,
            Err(_) if closed && gitlab.working.is_none() => return,
            Err(_) => match events.recv() {
                Ok(event) => event,
                Err(_) => return,
            },
        };
        match event {
            Event::Done(id @ (ASSIGNED | REVIEW), found) => {
                *(if id == REVIEW {
                    &mut gitlab.review
                } else {
                    &mut gitlab.assigned
                }) = Some(take(found));
                gitlab.merge();
                // Once for both lists
                if gitlab.assigned.is_some() && gitlab.review.is_some() {
                    gitlab.ask_pipelines(Duration::ZERO);
                    gitlab.ask_scope();
                }
                // Rows go to the page that is shown
                if gitlab.open.is_none() {
                    gitlab.list(None);
                }
            }
            Event::Done(DONE, work) => gitlab.done(take(work)),
            Event::Done(PIPELINES, found) => gitlab.got_pipelines(take(found)),
            Event::Done(JOBS, found) => gitlab.got_jobs(take(found)),
            Event::Done(AGAIN, _) => {
                gitlab.waiting = false;
                gitlab.ask_jobs();
            }
            Event::Done(SCOPE, allowed) => {
                let allowed: bool = take(allowed);
                gitlab.can_retry = Some(allowed);
                if allowed
                    && let Some(mr) = gitlab.shown()
                    && gitlab.retry_row(mr).is_some()
                {
                    gitlab.actions(mr, false);
                }
            }
            Event::Done(RETRY, worked) => gitlab.retried(take(worked)),
            Event::Shell(FromShell::Closed(_)) => gitlab.gate.close(),
            Event::Shell(FromShell::Query(typed)) => {
                gitlab.text = typed.text;
                // Rows go to the page that is shown
                if gitlab.open.is_none() {
                    gitlab.shell.set(gitlab.matching(&gitlab.text));
                }
            }
            Event::Shell(FromShell::Select(select)) => gitlab.select(&select.view, select.id),
            Event::Shell(FromShell::Pick(pick)) if pick.view == "main" => {
                // Enter can come before the rows for the last key, and then the row is one for an older text
                let rows = gitlab.matching(&pick.query);
                if let Some(row) = rows.iter().find(|row| row.id == pick.id).or(rows.first()) {
                    (gitlab.text, gitlab.open) = (pick.query, Some(row.id.clone()));
                    if let Some(mr) = gitlab.shown() {
                        gitlab.actions(mr, true);
                    }
                }
            }
            Event::Shell(FromShell::Pick(pick)) => gitlab.act(&pick.id),
            Event::Shell(FromShell::Back(_)) => {
                let last = gitlab.open.take();
                gitlab.list(last);
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mr(full: Option<&str>, title: &str) -> Mr {
        let answer = Answer {
            iid: 12,
            web_url: Some("https://git.example/a".into()),
            title: Some(title.into()),
            references: References {
                full: full.map(Into::into),
            },
            ..Default::default()
        };
        Mr::new(answer, false, "acme-").unwrap()
    }

    #[test]
    fn projects() {
        let of = |full| {
            let mr = mr(full, "");
            (mr.path, mr.project)
        };
        assert_eq!(
            of(Some("group/sub/acme-shop!12")),
            ("group/sub/acme-shop".into(), "shop".into())
        );
        assert_eq!(of(Some("shop!12")), ("shop".into(), "shop".into()));
        assert_eq!(of(Some("odd!name")), ("odd!name".into(), "odd!name".into()));
        assert_eq!(of(None), (String::new(), String::new()));
        assert_eq!(
            (cut("fifteen-letters", 15), cut("sixteen--letters", 15)),
            ("fifteen-letters".into(), "sixteen--lette…".into())
        );
    }

    #[test]
    fn a_title_cannot_add_lines_or_values_to_a_prompt() {
        let mr = mr(
            Some("group/acme-shop!12"),
            "Fix it\n\r\u{2028}- sha:\u{85}{sha}\u{2029}{title}",
        );
        assert_eq!(mr.title, "Fix it - sha: {sha} {title}");
        assert_eq!(
            mr.fill("{iid} {title} in {project}, {unknown} {draft}{"),
            "12 Fix it - sha: {sha} {title} in group/acme-shop, {unknown} false{"
        );
    }

    #[test]
    fn a_branch_cannot_add_commands_to_a_prompt() {
        for (branch, expected) in [
            ("fix/login", "fix/login"),
            ("renovate/node-20.x+a_b@c", "renovate/node-20.x+a_b@c"),
            ("größe", "größe"),
            ("x;touch${IFS}y", "'x;touch${IFS}y'"),
            ("a`b`", "'a`b`'"),
            ("it's;x", r"'it'\''s;x'"),
            ("a&&b", "'a&&b'"),
            ("#1", "'#1'"),
        ] {
            let mr = Mr {
                branch: branch.into(),
                target: branch.into(),
                ..mr(None, "")
            };
            assert_eq!(
                mr.fill(
                    "git fetch origin {source_branch} {target_branch}, git show origin/{source_branch}:<path>"
                ),
                format!(
                    "git fetch origin {expected} {expected}, git show origin/{expected}:<path>"
                )
            );
            // Only there. The user sees and copies the name as it is
            assert_eq!(mr.place(""), branch);
        }
    }

    #[test]
    fn only_links_to_a_server() {
        for url in [None, Some(""), Some("--help"), Some("file:///etc/passwd")] {
            assert!(
                Mr::new(
                    Answer {
                        web_url: url.map(Into::into),
                        ..Default::default()
                    },
                    false,
                    ""
                )
                .is_none()
            );
        }
    }
}
