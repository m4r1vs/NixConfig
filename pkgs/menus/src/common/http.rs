//! HTTP with `curl`. The whole request goes to its input, so a token is never in an argument, where every
//! program of the user could read it
use super::{
    run::{self, RunError},
    settings::Common,
};
use serde::de::DeserializeOwned;
use std::{collections::BTreeMap, fmt::Write, time::Duration};

#[derive(Clone, Copy, Default)]
pub struct Request<'a> {
    pub url: &'a str,
    pub headers: &'a [(&'a str, &'a str)],
    pub body: Option<&'a str>,
    /// For all of it, 10 s if not set
    pub limit: Duration,
    /// Takes any certificate. Only for the Hue bridge, which has made its own
    pub insecure: bool,
    /// If non-zero, refuse responses larger than this many bytes
    pub max_bytes: usize,
}

/// Where nobody answers at all, as a server behind a VPN that is off, waiting longer does not help
const CONNECT: Duration = Duration::from_secs(3);

/// An answer of the server, whatever its `status` is
#[derive(Clone, Debug, PartialEq)]
pub struct Reply {
    pub status: u16,
    /// By their names in lower case
    pub headers: BTreeMap<String, String>,
    pub body: String,
}
impl Reply {
    pub fn ok(&self) -> bool {
        (200..300).contains(&self.status)
    }
    pub fn json<T: DeserializeOwned>(&self) -> serde_json::Result<T> {
        serde_json::from_str(&self.body)
    }
}

pub fn get(common: &Common, request: Request) -> Result<Reply, RunError> {
    send(common, "GET", request)
}
pub fn put(common: &Common, request: Request) -> Result<Reply, RunError> {
    send(common, "PUT", request)
}
pub fn post(common: &Common, request: Request) -> Result<Reply, RunError> {
    send(common, "POST", request)
}

/// A part of a URL
pub fn encode(text: &str) -> String {
    text.bytes().fold(String::new(), |mut url, byte| {
        match byte {
            b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                url.push(byte as char)
            }
            _ => {
                let _ = write!(url, "%{byte:02X}");
            }
        }
        url
    })
}

/// A value in the configuration of curl
fn quote(text: &str) -> String {
    let mut quoted = String::from("\"");
    for c in text.chars() {
        match c {
            '"' | '\\' => quoted.extend(['\\', c]),
            '\n' => quoted.push_str("\\n"),
            '\r' => quoted.push_str("\\r"),
            '\t' => quoted.push_str("\\t"),
            // No text for a server has one, and curl would end the value there
            '\0' => {}
            _ => quoted.push(c),
        }
    }
    quoted + "\""
}

fn config(method: &str, request: &Request, limit: Duration) -> String {
    // What is printed after the body goes to standard error, so the body stays as it is
    let mut config = String::from(
        "silent\nshow-error\ngloboff\nproto = \"=http,https\"\nwrite-out = \"%{stderr}%{http_code} %{header_json}\"\n",
    );
    let mut set = |key: &str, value: &str| {
        let _ = writeln!(config, "{key} = {}", quote(value));
    };
    set("url", request.url);
    set("request", method);
    set("max-time", &limit.as_secs_f64().to_string());
    set(
        "connect-timeout",
        &limit.min(CONNECT).as_secs_f64().to_string(),
    );
    // A line break would begin another header
    for (name, value) in request.headers {
        set(
            "header",
            &format!("{name}: {}", value.replace(['\r', '\n'], " ").trim()),
        )
    }
    // As it is, also if it starts with an @, which would be a file with `data`
    if let Some(body) = request.body {
        set("data-raw", body)
    }
    if request.max_bytes > 0 {
        set("max-filesize", &request.max_bytes.to_string())
    }
    if request.insecure {
        config.push_str("insecure\n")
    }
    config
}

fn send(common: &Common, method: &str, request: Request) -> Result<Reply, RunError> {
    let limit = if request.limit.is_zero() {
        Duration::from_secs(10)
    } else {
        request.limit
    };
    // -q: not with the user's own curlrc
    let output = run::run(
        &[common.curl.as_str(), "-q", "--config", "-"],
        Some(config(method, &request, limit).as_bytes()),
        limit + Duration::from_secs(1),
    )
    .map_err(|error| match error {
        RunError::Failed { code: 28, .. } => RunError::Timeout,
        // `curl: (7) Failed to connect to …`, and what write-out says without an answer
        RunError::Failed { code, stderr, .. } => {
            let text = stderr
                .lines()
                .find_map(|line| line.strip_prefix("curl: (")?.split_once(") "))
                .map_or("", |(_, text)| text);
            RunError::Failed {
                code,
                stdout: String::new(),
                stderr: text.into(),
            }
        }
        error => error,
    })?;
    let broken = || RunError::new("curl did not say what the server answered");
    let (status, headers) = output.stderr.trim().split_once(' ').ok_or_else(broken)?;
    let headers: BTreeMap<String, Vec<String>> =
        serde_json::from_str(headers).map_err(|_| broken())?;
    Ok(Reply {
        status: status.parse().map_err(|_| broken())?,
        headers: headers
            .into_iter()
            .map(|(name, values)| (name.to_ascii_lowercase(), values.join(", ")))
            .collect(),
        body: output.stdout,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::common::test::{Answer, Response, fakes, server};

    #[test]
    fn requests_and_answers() {
        let fakes = fakes();
        let common: Common = fakes.settings(serde_json::json!({}));
        let server = server(|request| match request.path.as_str() {
            "/rooms?page=1&q=a%20b" => Response {
                headers: vec![("X-Next-Page".into(), "2".into())],
                ..r#"[{"name": "Küche"}]"#.into()
            },
            "/light" => Response {
                status: 207,
                ..request.body.as_str().into()
            },
            _ => Response {
                status: 404,
                ..Default::default()
            },
        });
        let url = format!("{}/rooms?page=1&q={}", server.url, encode("a b"));
        let reply = get(
            &common,
            Request {
                url: &url,
                headers: &[("PRIVATE-TOKEN", "se\"cr\\et\nX-Evil: 1")],
                ..Default::default()
            },
        )
        .unwrap();
        assert!(reply.ok());
        assert_eq!(reply.headers["x-next-page"], "2");
        assert_eq!(
            reply.json::<serde_json::Value>().unwrap()[0]["name"],
            "Küche"
        );
        let seen = &server.requests()[0];
        assert_eq!(
            (seen.method.as_str(), seen.headers["private-token"].as_str()),
            ("GET", "se\"cr\\et X-Evil: 1")
        );
        assert!(!seen.headers.contains_key("x-evil"));

        let body = "@/etc/passwd \"{\\\"on\\\":[1]}\"\n\tä";
        let reply = put(
            &common,
            Request {
                url: &format!("{}/light", server.url),
                headers: &[("Content-Type", "application/json")],
                body: Some(body),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!((reply.status, reply.body.as_str()), (207, body));
        assert_eq!(
            (
                server.requests()[1].method.as_str(),
                server.requests()[1].headers["content-type"].as_str()
            ),
            ("PUT", "application/json")
        );

        let reply = post(
            &common,
            Request {
                url: &format!("{}/[x]", server.url),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(
            (reply.status, reply.ok(), reply.body.as_str()),
            (404, false, "")
        );
    }

    #[test]
    fn no_answer() {
        let fakes = fakes();
        let common: Common = fakes.settings(serde_json::json!({}));
        // Nobody listens on port 1
        let Err(RunError::Failed {
            code: 7, stderr, ..
        }) = get(
            &common,
            Request {
                url: "http://127.0.0.1:1/?appid=secret",
                ..Default::default()
            },
        )
        else {
            panic!("connected")
        };
        assert!(
            stderr.contains("127.0.0.1") && !stderr.contains("secret") && !stderr.contains("curl"),
            "{stderr}"
        );
        let server = server(|_| {
            std::thread::sleep(Duration::from_secs(3));
            "late".into()
        });
        let request = Request {
            url: &server.url,
            limit: Duration::from_millis(200),
            ..Default::default()
        };
        assert_eq!(get(&common, request), Err(RunError::Timeout));
        assert!(
            get(
                &common,
                Request {
                    url: "file:///etc/passwd",
                    ..Default::default()
                }
            )
            .is_err()
        );
    }

    #[test]
    fn no_secret_in_the_arguments() {
        let fakes = fakes();
        let mut common: Common = fakes.settings(serde_json::json!({}));
        common.curl = fakes.program("curl");
        fakes.answer(
            "curl",
            "-q",
            Answer {
                err: "200 {}".into(),
                ..Default::default()
            },
        );
        get(
            &common,
            Request {
                url: "https://example.org",
                headers: &[("Authorization", "Bearer hidden")],
                ..Default::default()
            },
        )
        .unwrap();
        let call = &fakes.calls("curl")[0];
        assert_eq!(call.args, ["-q", "--config", "-"]);
        assert!(
            call.input
                .contains(r#"header = "Authorization: Bearer hidden""#)
        );
    }
}
