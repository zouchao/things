//! `errand` 命令行（design.md §9.1）。连上正在运行的 Errand.app，不自己打开数据库。
//!
//! 退出码：0 成功，1 应用拒绝（参数非法、外部添加未打开等，错误码写在 stderr），
//! 2 用法错误，3 应用没有运行。

use std::io::{IsTerminal, Write};
use std::path::PathBuf;
use std::process::ExitCode;

use errand_cli::{args, client, server, Reply, Request};

fn data_dir() -> PathBuf {
    if let Some(dir) = std::env::var_os("ERRAND_DATA_DIR").filter(|d| !d.is_empty()) {
        return PathBuf::from(dir);
    }
    default_data_dir()
}

#[cfg(not(windows))]
fn default_data_dir() -> PathBuf {
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default();
    home.join("Library/Application Support/Errand")
}

/// `%APPDATA%\Errand`（design.md §5）。
#[cfg(windows)]
fn default_data_dir() -> PathBuf {
    let roaming = std::env::var_os("APPDATA")
        .map(PathBuf::from)
        .unwrap_or_default();
    roaming.join("Errand")
}

/// 提示用户打开哪个应用。
const APP: &str = if cfg!(windows) {
    "Errand"
} else {
    "Errand.app"
};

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
            eprintln!("errand: {e}");
            return ExitCode::from(2);
        }
    };
    let socket = server::socket_path(&data_dir());
    let reply = match client::send(&socket, &url) {
        Ok(reply) => reply,
        Err(e) => {
            eprintln!(
                "errand: Errand is not running ({}: {e}). Open {APP} and try again.",
                socket.display()
            );
            return ExitCode::from(3);
        }
    };
    if json {
        println!("{}", reply.to_line());
    }
    match reply {
        Reply::Created { id } | Reply::ShowItem { id } | Reply::Changed { id } => {
            if !json {
                println!("{id}");
            }
            ExitCode::SUCCESS
        }
        Reply::ShowView { view } => {
            if !json {
                println!("{view}");
            }
            ExitCode::SUCCESS
        }
        // 每个窗口一行：叠放顺序（0 在最后面）、列表、位置大小、Slim Mode。
        Reply::Windows { windows } => {
            if !json {
                for (i, w) in windows.iter().enumerate() {
                    println!(
                        "{i}\t{}\t{} {} {}x{}{}",
                        w.view,
                        w.x,
                        w.y,
                        w.width,
                        w.height,
                        if w.sidebar_hidden { "\tslim" } else { "" }
                    );
                }
            }
            ExitCode::SUCCESS
        }
        // 和剪贴板里的一样，一个字节不多：末尾不加换行，只在终端里看时加，免得提示符接在后面。
        Reply::Text { text } => {
            let mut out = std::io::stdout();
            let end = if out.is_terminal() && !text.is_empty() {
                "\n"
            } else {
                ""
            };
            let written = if json {
                Ok(())
            } else {
                out.write_all(format!("{text}{end}").as_bytes())
                    .and_then(|()| out.flush())
            };
            match written {
                // `| head` 提前关了管道不算错，别的（磁盘满了）要说。
                Err(e) if e.kind() != std::io::ErrorKind::BrokenPipe => {
                    eprintln!("errand: cannot write the text: {e}");
                    ExitCode::from(1)
                }
                _ => ExitCode::SUCCESS,
            }
        }
        Reply::Error { code, message } => {
            eprintln!("errand: {code}: {message}");
            ExitCode::from(1)
        }
    }
}
