//! Local wall-clock helpers for menus that show curves over time (`powermode`, `nightlight`).
use std::{
    env,
    ffi::c_long,
    sync::OnceLock,
    time::{SystemTime, UNIX_EPOCH},
};

/// `45 min`, `2 h`, `1 h 30`
pub fn span(minutes: i64) -> String {
    match (minutes / 60, minutes % 60) {
        (0, m) => format!("{m} min"),
        (h, 0) => format!("{h} h"),
        (h, m) => format!("{h} h {m:02}"),
    }
}

/// Seconds since 1970. `WAYLAND_SHELL_NOW=19:40` pins the time of day for tests and screenshots.
pub fn now() -> i64 {
    static OFF: OnceLock<i64> = OnceLock::new();
    let real = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |t| t.as_secs() as i64);
    real + OFF.get_or_init(|| {
        let wanted = env::var("WAYLAND_SHELL_NOW").ok().and_then(|t| {
            let (h, m) = t.split_once(':')?;
            Some(h.parse::<i64>().ok()? * 60 + m.parse::<i64>().ok()?)
        });
        wanted.map_or(0, |wanted| (wanted - of_day(real)) * 60)
    })
}

/// `23:15` in local time
pub fn clock(at: i64) -> String {
    let m = of_day(at);
    format!("{:02}:{:02}", m / 60, m % 60)
}

/// Minutes since local midnight
pub fn of_day(at: i64) -> i64 {
    // As much of `struct tm` as is read, with ample trailing padding for any libc
    #[repr(C, align(8))]
    struct Tm {
        second: i32,
        minute: i32,
        hour: i32,
        rest: [u8; 116],
    }
    unsafe extern "C" {
        fn localtime_r(at: *const c_long, to: *mut Tm) -> *mut Tm;
    }
    let mut tm = Tm {
        second: 0,
        minute: 0,
        hour: 0,
        rest: [0; 116],
    };
    // SAFETY: both pointers are valid and `tm` is larger than POSIX `struct tm`
    unsafe { localtime_r(&(at as c_long), &mut tm) };
    i64::from(tm.hour) * 60 + i64::from(tm.minute)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formats_spans_and_clock() {
        assert_eq!(span(45), "45 min");
        assert_eq!(span(120), "2 h");
        assert_eq!(span(95), "1 h 35");
        let c = clock(now());
        assert_eq!(c.len(), 5);
        assert_eq!(&c[2..3], ":");
    }
}
