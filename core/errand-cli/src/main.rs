//! `daybook` 命令行（design.md §9.1）。连上正在运行的 Daybook.app，不自己打开数据库。
//!
//! 退出码：0 成功，1 应用拒绝（参数非法、外部添加未打开等，错误码写在 stderr），
//! 2 用法错误，3 应用没有运行。

use std::path::PathBuf;
use std::process::ExitCode;

use daybook_cli::{args, client, server, Reply, Request};

fn data_dir() -> PathBuf {
    if let Some(dir) = std::env::var_os("DAYBOOK_DATA_DIR").filter(|d| !d.is_empty()) {
        return PathBuf::from(dir);
    }
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default();
    home.join("Library/Application Support/Daybook")
}

fn main() -> ExitCode {
    let argv: Vec<String> = std::env::args().skip(1).collect();
    let json = argv.iter().any(|a| a == "--json");
    let url = match args::parse(&argv) {
        Ok(Request::Url(url)) => url,
        Ok(Request::Help) => {
            println!("{}", args::USAGE);
            return ExitCode::SUCCESS;
        }
        Err(e) => {
            eprintln!("daybook: {e}");
            return ExitCode::from(2);
        }
    };
    let socket = server::socket_path(&data_dir());
    let reply = match client::send(&socket, &url) {
        Ok(reply) => reply,
        Err(e) => {
            eprintln!(
                "daybook: Daybook is not running ({}: {e}). Open Daybook.app and try again.",
                socket.display()
            );
            return ExitCode::from(3);
        }
    };
    if json {
        println!("{}", reply.to_line());
    }
    match reply {
        Reply::Ok { id, view, .. } => {
            if !json {
                if let Some(v) = id.or(view) {
                    println!("{v}");
                }
            }
            ExitCode::SUCCESS
        }
        Reply::Error { code, message } => {
            eprintln!("daybook: {code}: {message}");
            ExitCode::from(1)
        }
    }
}
