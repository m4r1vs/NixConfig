//! Pipelines of merge requests as GitLab reports them. GraphQL answers for up to 10 merge requests
//! in one query, where REST would need multiple requests per merge request.
use super::{http, prelude::*, text::clean};
use serde_json::{Value, json};

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Pipeline {
    pub id: u64,
    pub state: Progress,
    pub stages: Vec<(String, Progress)>,
    pub jobs: Vec<Job>,
    /// Seconds since 1970
    pub started: Option<f64>,
    /// In seconds
    pub took: Option<f64>,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Job {
    pub id: u64,
    pub name: String,
    pub stage: String,
    pub state: Progress,
    pub started: Option<f64>,
    pub took: Option<f64>,
}

pub struct Server<'a> {
    pub common: &'a Common,
    pub url: &'a str,
    pub token: &'a str,
}

/// Merge requests per GraphQL query. GitLab rejects queries that exceed its complexity limit
const MOST: usize = 10;
/// Lines of a job log kept from the end
const LINES: usize = 10;
/// Tail range requested for job logs so multi-MB CI traces are never downloaded in full
const LOG_RANGE: &str = "bytes=-65536";
/// Hard upper bound on job log responses in case a server ignores `Range`
const LOG_MAX_BYTES: usize = 262_144;

fn progress(status: &str, group: &str) -> Progress {
    match (status.to_ascii_uppercase().as_str(), group) {
        (_, "success-with-warnings" | "failed-with-warnings") => Progress::Warning,
        ("RUNNING" | "CANCELING", _) => Progress::Running,
        ("SUCCESS", _) => Progress::Done,
        ("FAILED", _) => Progress::Failed,
        ("MANUAL" | "SCHEDULED", _) => Progress::Manual,
        ("SKIPPED" | "CANCELED", _) => Progress::Skipped,
        _ => Progress::Waiting,
    }
}

/// `2026-01-31T12:00:00Z` or with an offset, as seconds since 1970
fn seconds(time: &str) -> Option<f64> {
    let number = |range| {
        time.get::<std::ops::Range<usize>>(range)?
            .parse::<i64>()
            .ok()
    };
    let (year, month, day) = (number(0..4)?, number(5..7)?, number(8..10)?);
    // Days of the civil calendar, with years that begin in March
    let (y, m) = if month > 2 {
        (year, month - 3)
    } else {
        (year - 1, month + 9)
    };
    let days =
        365 * y + y.div_euclid(4) - y.div_euclid(100) + y.div_euclid(400) + (153 * m + 2) / 5 + day
            - 1
            - 719_468;
    let offset = match time.get(19..)?.find(['+', '-']) {
        Some(at) => {
            let at = 19 + at;
            let minutes = number(at + 1..at + 3)? * 60 + number(at + 4..at + 6)?;
            if time[at..].starts_with('-') {
                -minutes
            } else {
                minutes
            }
        }
        None => 0,
    };
    Some(
        (days * 86400 + number(11..13)? * 3600 + number(14..16)? * 60 + number(17..19)?
            - offset * 60) as f64,
    )
}

/// The numeric ID at the end of `gid://gitlab/Ci::Pipeline/12`
fn number(id: &Value) -> u64 {
    id.as_str()
        .and_then(|id| id.rsplit('/').next()?.parse().ok())
        .unwrap_or_default()
}
fn name(value: &Value) -> String {
    clean(value.as_str().unwrap_or_default())
}

fn pipeline(answer: &Value) -> Option<Pipeline> {
    let all = |value: &Value| value["nodes"].as_array().cloned().unwrap_or_default();
    let status = answer["status"].as_str()?;
    let stages: Vec<_> = all(&answer["stages"])
        .iter()
        .map(|stage| {
            (
                name(&stage["name"]),
                progress(
                    stage["status"].as_str().unwrap_or_default(),
                    stage["detailedStatus"]["group"]
                        .as_str()
                        .unwrap_or_default(),
                ),
            )
        })
        .collect();
    let mut jobs: Vec<Job> = all(&answer["jobs"])
        .iter()
        .map(|job| {
            let state = match progress(job["status"].as_str().unwrap_or_default(), "") {
                Progress::Failed if job["allowFailure"] == true => Progress::Warning,
                state => state,
            };
            Job {
                id: number(&job["id"]),
                name: name(&job["name"]),
                stage: name(&job["stage"]["name"]),
                state,
                started: job["startedAt"].as_str().and_then(seconds),
                took: job["duration"].as_f64(),
            }
        })
        .collect();
    // GitLab returns newest first; sort by stage order then job id
    jobs.sort_by_key(|job| {
        (
            stages.iter().position(|(name, _)| *name == job.stage),
            job.id,
        )
    });
    let state = progress(
        status,
        if stages.iter().any(|(_, state)| *state == Progress::Warning)
            && status.eq_ignore_ascii_case("success")
        {
            "success-with-warnings"
        } else {
            ""
        },
    );
    Some(Pipeline {
        id: number(&answer["id"]),
        state,
        stages,
        jobs,
        started: answer["startedAt"].as_str().and_then(seconds),
        took: answer["duration"].as_f64(),
    })
}

impl Server<'_> {
    fn api(&self, path: &str) -> String {
        format!("{}/api/{path}", self.url.trim_end_matches('/'))
    }

    /// The newest pipeline of each merge request, by `(project_path, iid)`, in the same order.
    /// `None` if GitLab does not answer; an element is `None` if that MR has no pipeline.
    pub fn pipelines(
        &self,
        requests: &[(String, u64)],
        jobs: bool,
    ) -> Option<Vec<Option<Pipeline>>> {
        let mut found = vec![];
        for part in requests.chunks(MOST) {
            let jobs = if jobs {
                " jobs(first: 100) { nodes { id name status allowFailure startedAt duration stage { name } } }"
            } else {
                ""
            };
            let query: String = part
                .iter()
                .enumerate()
                .map(|(n, (path, iid))| {
                    format!(
                        "m{n}: project(fullPath: {}) {{ mergeRequest(iid: \"{iid}\") {{ headPipeline {{ id status startedAt duration stages {{ nodes {{ name status detailedStatus {{ group }} }} }}{jobs} }} }} }} ",
                        json!(path)
                    )
                })
                .collect();
            let body = json!({ "query": format!("{{ {query}}}") }).to_string();
            let headers = [
                ("PRIVATE-TOKEN", self.token),
                ("Content-Type", "application/json"),
            ];
            let reply = http::post(
                self.common,
                http::Request {
                    url: &self.api("graphql"),
                    headers: &headers,
                    body: Some(&body),
                    ..Default::default()
                },
            )
            .ok()
            .filter(http::Reply::ok)?;
            let answer: Value = reply.json().ok()?;
            let data = answer.get("data").filter(|data| data.is_object())?;
            found.extend(
                (0..part.len())
                    .map(|n| pipeline(&data[format!("m{n}")]["mergeRequest"]["headPipeline"])),
            );
        }
        Some(found)
    }

    /// The tail of a job trace, bounded via `Range` and `max_bytes` so multi-MB logs stay fast.
    pub fn log(&self, project: u64, job: u64) -> Option<String> {
        let reply = http::get(
            self.common,
            http::Request {
                url: &self.api(&format!("v4/projects/{project}/jobs/{job}/trace")),
                headers: &[("PRIVATE-TOKEN", self.token), ("Range", LOG_RANGE)],
                max_bytes: LOG_MAX_BYTES,
                ..Default::default()
            },
        )
        .ok()
        .filter(http::Reply::ok)?;
        Some(end(&reply.body)).filter(|text| !text.is_empty())
    }

    /// Checks whether the token has the `"api"` scope needed to retry pipelines.
    /// Returns `false` if `"api"` is absent or the check fails.
    pub fn can_retry(&self) -> bool {
        let Some(reply) = http::get(
            self.common,
            http::Request {
                url: &self.api("v4/personal_access_tokens/self"),
                headers: &[("PRIVATE-TOKEN", self.token)],
                ..Default::default()
            },
        )
        .ok()
        .filter(http::Reply::ok) else {
            return false;
        };
        let Ok(info) = reply.json::<Value>() else {
            return false;
        };
        info["scopes"]
            .as_array()
            .is_some_and(|scopes| scopes.iter().any(|scope| scope.as_str() == Some("api")))
    }

    /// Retries failed jobs in a pipeline
    pub fn retry(&self, project: u64, pipeline: u64) -> bool {
        http::post(
            self.common,
            http::Request {
                url: &self.api(&format!("v4/projects/{project}/pipelines/{pipeline}/retry")),
                headers: &[("PRIVATE-TOKEN", self.token)],
                ..Default::default()
            },
        )
        .is_ok_and(|reply| reply.ok())
    }
}

/// The last lines of a trace, without ANSI sequences or GitLab collapsible section markers
fn end(log: &str) -> String {
    let start = log.len().saturating_sub(60_000);
    let log = &log[(start..log.len())
        .find(|at| log.is_char_boundary(*at))
        .unwrap_or(log.len())..];
    let lines: Vec<String> = log
        .lines()
        .map(|line| {
            // A line overwritten via carriage return (e.g. progress bar) counts as its last state
            let line = line
                .trim_end_matches('\r')
                .rsplit('\r')
                .next()
                .unwrap_or_default();
            let (mut text, mut chars) = (String::new(), line.chars().peekable());
            while let Some(c) = chars.next() {
                if c == '\u{1b}' {
                    if chars.next_if_eq(&'[').is_some() {
                        while chars.next().is_some_and(|c| !c.is_ascii_alphabetic()) {}
                    }
                } else if !c.is_control() || c == '\t' {
                    text.push(c);
                }
            }
            text.trim_end().into()
        })
        .filter(|line: &String| {
            !line.is_empty()
                && !line.starts_with("section_")
                && !line.starts_with("Cleaning up project directory")
        })
        .collect();
    lines[lines.len().saturating_sub(LINES)..].join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::common::test::{Response, fakes, server};

    #[test]
    fn times() {
        assert_eq!(seconds("1970-01-01T00:00:00Z"), Some(0.0));
        assert_eq!(seconds("2024-02-29T12:30:05Z"), Some(1_709_209_805.0));
        assert_eq!(
            seconds("2024-02-29T14:30:05.123+02:00"),
            Some(1_709_209_805.0)
        );
        assert_eq!((seconds(""), seconds("soon")), (None, None));
    }

    #[test]
    fn what_a_job_printed() {
        assert_eq!(
            end(
                "section_start:1:a\r\u{1b}[0K\u{1b}[32;1m$ make\u{1b}[0;m\r\n\n 1%\r 99%\nERROR: ü\n"
            ),
            "$ make\n 99%\nERROR: ü"
        );
        assert_eq!(end(&"ü\n".repeat(50_000)).lines().count(), LINES);
        assert_eq!(end(""), "");
    }

    #[test]
    fn an_answer() {
        let answer = json!({
            "id": "gid://gitlab/Ci::Pipeline/12",
            "status": "SUCCESS",
            "startedAt": "1970-01-01T00:01:00Z",
            "duration": 7,
            "stages": {
                "nodes": [
                    { "name": "build", "status": "success", "detailedStatus": { "group": "success" } },
                    { "name": "test", "status": "success", "detailedStatus": { "group": "success-with-warnings" } }
                ]
            },
            "jobs": {
                "nodes": [
                    { "id": "gid://gitlab/Ci::Build/9", "name": "lint", "status": "FAILED", "allowFailure": true, "stage": { "name": "test" } },
                    { "id": "gid://gitlab/Ci::Build/3", "name": "app", "status": "SUCCESS", "duration": 4.0, "stage": { "name": "build" } }
                ]
            }
        });
        let found = pipeline(&answer).unwrap();
        assert_eq!(
            (found.id, found.state, found.started, found.took),
            (12, Progress::Warning, Some(60.0), Some(7.0))
        );
        assert_eq!(
            found
                .jobs
                .iter()
                .map(|job| (job.name.as_str(), job.state))
                .collect::<Vec<_>>(),
            [("app", Progress::Done), ("lint", Progress::Warning)]
        );
        assert_eq!(pipeline(&Value::Null), None);
    }

    #[test]
    fn log_requests_tail_range_and_bounds_huge_responses() {
        let fakes = fakes();
        let common: Common = fakes.settings(json!({}));

        // 1. Server honors `Range: bytes=-65536` on a huge trace (500 KiB) and replies 206 with tail
        let tail_srv = server(|req| {
            let mut full = "noise line\n".repeat(50_000);
            full.push_str("ERROR: boom\n");
            if req.headers.get("range").map(String::as_str) == Some("bytes=-65536") {
                let start = full.len().saturating_sub(65_536);
                Response {
                    status: 206,
                    body: full[start..].into(),
                    ..Default::default()
                }
            } else {
                Response {
                    status: 200,
                    body: full,
                    ..Default::default()
                }
            }
        });
        let log = Server {
            common: &common,
            url: &tail_srv.url,
            token: "glpat-test",
        }
        .log(41, 7)
        .expect("tail log");
        assert!(log.ends_with("ERROR: boom"), "{log}");
        assert_eq!(log.lines().count(), LINES);
        let req = &tail_srv.requests()[0];
        assert_eq!(
            req.headers.get("range").map(String::as_str),
            Some("bytes=-65536")
        );
        assert_eq!(
            req.headers.get("private-token").map(String::as_str),
            Some("glpat-test")
        );

        // 2. Server ignores `Range` and sends >262_144 bytes; `max_bytes` safely rejects it
        let huge_srv = server(|_| Response {
            status: 200,
            body: "x".repeat(400_000),
            ..Default::default()
        });
        let bounded = Server {
            common: &common,
            url: &huge_srv.url,
            token: "glpat-test",
        }
        .log(41, 8);
        assert_eq!(bounded, None);
        assert_eq!(
            huge_srv.requests()[0]
                .headers
                .get("range")
                .map(String::as_str),
            Some("bytes=-65536")
        );
    }

    #[test]
    fn token_scope_check_requires_api_scope() {
        let fakes = fakes();
        let common: Common = fakes.settings(json!({}));

        for (response, expected) in [
            (Response::from(r#"{"scopes":["api"]}"#), true),
            (Response::from(r#"{"scopes":["read_user","api"]}"#), true),
            (Response::from(r#"{"scopes":["read_api"]}"#), false),
            (Response::from(r#"{"scopes":[]}"#), false),
            (
                Response {
                    status: 403,
                    ..r#"{"message":"forbidden"}"#.into()
                },
                false,
            ),
            (Response::from("not json"), false),
        ] {
            let srv = server(move |_| response.clone());
            let ok = Server {
                common: &common,
                url: &srv.url,
                token: "glpat-secret",
            }
            .can_retry();
            assert_eq!(ok, expected);
            let req = &srv.requests()[0];
            assert_eq!(req.path, "/api/v4/personal_access_tokens/self");
            assert_eq!(
                req.headers.get("private-token").map(String::as_str),
                Some("glpat-secret")
            );
        }
    }

    #[test]
    fn graphql_batches_ten_merge_requests_per_query() {
        let fakes = fakes();
        let common: Common = fakes.settings(json!({}));
        let srv = server(|req| {
            let body: Value = serde_json::from_str(&req.body).unwrap();
            let q = body["query"].as_str().unwrap();
            let mut data = serde_json::Map::new();
            for n in 0..MOST {
                if q.contains(&format!("m{n}:")) {
                    data.insert(
                        format!("m{n}"),
                        json!({
                            "mergeRequest": {
                                "headPipeline": {
                                    "id": format!("gid://gitlab/Ci::Pipeline/{}", n + 1),
                                    "status": "SUCCESS",
                                    "stages": { "nodes": [] }
                                }
                            }
                        }),
                    );
                }
            }
            json!({ "data": data }).to_string().as_str().into()
        });
        let mrs: Vec<(String, u64)> = (1..=12).map(|i| ("acme/shop".into(), i)).collect();
        let found = Server {
            common: &common,
            url: &srv.url,
            token: "glpat-test",
        }
        .pipelines(&mrs, false)
        .unwrap();
        assert_eq!(found.len(), 12);
        assert_eq!(srv.requests().len(), 2);
    }
}
