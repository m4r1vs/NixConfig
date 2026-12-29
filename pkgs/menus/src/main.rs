use std::{env, path::Path, process::ExitCode};

fn main() -> ExitCode {
    let mut args = env::args().skip(1);
    let (Some(name), Some(settings)) = (args.next(), args.next()) else {
        eprintln!("menus NAME SETTINGS.json [ARG]…");
        return ExitCode::from(2);
    };
    menus::open(&name, Path::new(&settings), args.collect()).unwrap_or_else(|| {
        eprintln!("menus: there is no menu {name}");
        ExitCode::from(2)
    })
}
