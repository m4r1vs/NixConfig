//! Notifications, only for what ends when the window is gone. While it is open, use `Shell::error` and `note`
use super::{run, settings::Common};

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum Urgency { Low, #[default] Normal, Critical }

#[derive(Clone, Copy, Debug, Default)]
pub struct Notice<'a> {
    pub title: &'a str,
    pub body: &'a str,
    pub urgency: Urgency,
    /// Such as `nix-mascot-confused`
    pub icon: &'a str,
    /// The path of one
    pub picture: &'a str,
    /// Replaces the last one with the same tag
    pub tag: &'a str,
    /// How long it is shown, 0 for as long as usual
    pub ms: u32,
    /// Not kept in the notification center
    pub transient: bool,
}

/// Does not wait. It is shown also if the menu ends right after it
pub fn send(common: &Common, notice: Notice) {
    let urgency = match notice.urgency { Urgency::Low => "low", Urgency::Normal => "normal", Urgency::Critical => "critical" };
    let mut args = vec!["-u".to_string(), urgency.into()];
    if !notice.icon.is_empty() { args.extend(["-n".into(), notice.icon.into()]) }
    if !notice.picture.is_empty() { args.extend(["-i".into(), notice.picture.into()]) }
    if !notice.tag.is_empty() { args.extend(["-h".into(), format!("string:synchronous:{}", notice.tag)]) }
    if notice.ms > 0 { args.extend(["-t".into(), notice.ms.to_string()]) }
    if notice.transient { args.push("-e".into()) }
    // A text can start with a dash
    args.extend(["--".into(), notice.title.into(), notice.body.into()]);
    let _ = run::detached(&run::argv(&common.notify, args));
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::common::test::fakes;

    #[test]
    fn arguments_of_notify_send() {
        let fakes = fakes();
        let common: Common = fakes.settings(serde_json::json!({}));
        send(&common, Notice { title: "-5 °C", body: "a\nb", ..Default::default() });
        assert_eq!(fakes.wait("notify", 1)[0].args, ["-u", "normal", "--", "-5 °C", "a\nb"]);
        send(&common, Notice { title: "SSH", icon: "nix-mascot-confused", tag: "ssh", ms: 2000, transient: true, urgency: Urgency::Low, ..Default::default() });
        assert_eq!(fakes.wait("notify", 2)[1].args, ["-u", "low", "-n", "nix-mascot-confused", "-h", "string:synchronous:ssh", "-t", "2000", "-e", "--", "SSH", ""]);
        send(&common, Notice { title: "New", picture: "/a b.jpg", ..Default::default() });
        assert_eq!(fakes.wait("notify", 3)[2].args, ["-u", "normal", "-i", "/a b.jpg", "--", "New", ""]);
    }
}
