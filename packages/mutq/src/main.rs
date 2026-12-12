//! mutq: queue cargo-mutants passes on the server, let Claude Code fix the
//! tests from the results, and open a pull request. See docs/mutq.md.
//!
//! The same binary runs everywhere. On the server (MUTQ_LOCAL set by
//! home/mutq.nix) it talks to pueue directly; anywhere else it forwards the
//! command to the server over Tailscale SSH.

mod job;

use std::process::{Command, ExitCode, Stdio};

use anyhow::{Context, Result, bail};
use clap::{Parser, Subcommand};

/// pueue group the jobs run in, one at a time.
const GROUP: &str = "mutq";

#[derive(Parser)]
#[command(
    version,
    about = "Queue cargo-mutants passes on the server and open a PR with the test fixes"
)]
struct Cli {
    #[command(subcommand)]
    command: Cmd,
}

#[derive(Subcommand)]
enum Cmd {
    /// Queue a repository: OWNER/REPO or any github.com URL of it.
    Add {
        #[arg(value_parser = parse_repo)]
        repo: String,
        /// Branch to test and open the PR against (default: the repo's default branch).
        #[arg(long, value_parser = parse_branch)]
        base: Option<String>,
    },
    /// Show queued, running and finished jobs.
    #[command(alias = "ls")]
    Status,
    /// Print a job's output.
    Log { id: u32 },
    /// Stream a running job's output.
    Follow { id: u32 },
    /// Stop a running job, or drop a queued one.
    Cancel { id: u32 },
    /// Run one job in the foreground (what the queue executes).
    Run {
        #[arg(value_parser = parse_repo)]
        repo: String,
        #[arg(long, value_parser = parse_branch)]
        base: Option<String>,
    },
}

impl Cmd {
    /// The command line again, from validated values only: it is sent through
    /// the server's login shell, so nothing unchecked may reach it.
    fn to_args(&self) -> Vec<String> {
        let with_base = |name: &str, repo: &str, base: &Option<String>| {
            let mut v = vec![name.to_owned(), repo.to_owned()];
            if let Some(b) = base {
                v.extend(["--base".to_owned(), b.clone()]);
            }
            v
        };
        match self {
            Cmd::Add { repo, base } => with_base("add", repo, base),
            Cmd::Run { repo, base } => with_base("run", repo, base),
            Cmd::Status => vec!["status".into()],
            Cmd::Log { id } => vec!["log".into(), id.to_string()],
            Cmd::Follow { id } => vec!["follow".into(), id.to_string()],
            Cmd::Cancel { id } => vec!["cancel".into(), id.to_string()],
        }
    }
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let result = if std::env::var_os("MUTQ_LOCAL").is_some() {
        local(&cli.command)
    } else {
        forward(&cli.command)
    };
    match result {
        Ok(code) => code,
        Err(e) => {
            eprintln!("mutq: {e:#}");
            ExitCode::FAILURE
        }
    }
}

fn forward(cmd: &Cmd) -> Result<ExitCode> {
    let host = std::env::var("MUTQ_HOST").unwrap_or_else(|_| "desu@desu".into());
    let mut ssh = Command::new("ssh");
    // A terminal only where something streams (follow) or runs for hours (run),
    // so Ctrl-C reaches the far side.
    if matches!(cmd, Cmd::Follow { .. } | Cmd::Run { .. }) {
        ssh.arg("-t");
    }
    let status = ssh
        .arg(&host)
        .arg("mutq")
        .args(cmd.to_args())
        .status()
        .context("running ssh")?;
    Ok(exit_code(status))
}

fn local(cmd: &Cmd) -> Result<ExitCode> {
    match cmd {
        Cmd::Add { repo, base } => add(repo, base.as_deref()),
        Cmd::Run { repo, base } => job::run(repo, base.as_deref()).map(|()| ExitCode::SUCCESS),
        Cmd::Status => pueue(&["status", "--group", GROUP]),
        Cmd::Log { id } => pueue(&["log", &id.to_string()]),
        Cmd::Follow { id } => pueue(&["follow", &id.to_string()]),
        Cmd::Cancel { id } => {
            let id = id.to_string();
            // kill only applies to a running job; remove clears it either way.
            let _ = Command::new("pueue")
                .args(["kill", &id])
                .stderr(Stdio::null())
                .status();
            pueue(&["remove", &id])
        }
    }
}

fn add(repo: &str, base: Option<&str>) -> Result<ExitCode> {
    // Fail now, not hours later in the queue, if the server cannot see the repo.
    let out = Command::new("gh")
        .args([
            "repo",
            "view",
            repo,
            "--json",
            "nameWithOwner",
            "-q",
            ".nameWithOwner",
        ])
        .output()
        .context("running gh (is it logged in on the server? `gh auth login`)")?;
    if !out.status.success() {
        bail!(
            "cannot access {repo} on GitHub: {}",
            String::from_utf8_lossy(&out.stderr).trim()
        );
    }
    let repo = String::from_utf8(out.stdout)?.trim().to_owned();

    // Created on first use; an existing group (and any parallel limit set on it
    // by hand) is left as it is.
    let _ = Command::new("pueue")
        .args(["group", "add", GROUP, "--parallel", "1"])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();

    let home = std::env::var("HOME").context("HOME is not set")?;
    let mut task = vec!["mutq", "run", repo.as_str()];
    if let Some(b) = base {
        task.extend(["--base", b]);
    }
    let out = Command::new("pueue")
        .args(["add", "--print-task-id", "--group", GROUP, "--label", &repo])
        .args(["--working-directory", &home, "--"])
        .args(&task)
        .output()
        .context("running pueue")?;
    if !out.status.success() {
        bail!(
            "pueue add failed: {}",
            String::from_utf8_lossy(&out.stderr).trim()
        );
    }
    let id = String::from_utf8_lossy(&out.stdout).trim().to_owned();
    println!("queued #{id}: {repo}");
    println!("  mutq log {id}    mutq follow {id}    mutq status");
    Ok(ExitCode::SUCCESS)
}

fn pueue(args: &[&str]) -> Result<ExitCode> {
    let status = Command::new("pueue")
        .args(args)
        .status()
        .context("running pueue")?;
    Ok(exit_code(status))
}

fn exit_code(status: std::process::ExitStatus) -> ExitCode {
    ExitCode::from(status.code().map_or(1, |c| u8::try_from(c).unwrap_or(1)))
}

/// A GitHub repository as OWNER/REPO, from that form or any URL of it.
fn parse_repo(s: &str) -> Result<String, String> {
    let s = s.trim();
    let path = [
        "https://github.com/",
        "http://github.com/",
        "github.com/",
        "git@github.com:",
    ]
    .iter()
    .find_map(|p| s.strip_prefix(p))
    .unwrap_or(s);
    let path = path.trim_end_matches('/');
    let path = path.strip_suffix(".git").unwrap_or(path);
    let mut parts = path.split('/');
    let (Some(owner), Some(name)) = (parts.next(), parts.next()) else {
        return Err(format!("expected OWNER/REPO, got {s:?}"));
    };
    // Anything after OWNER/REPO in a URL (/tree/main, /pulls) is not part of it.
    let ok = |p: &str| {
        !p.is_empty()
            && p != "."
            && p != ".."
            && !p.starts_with('-')
            && p.chars()
                .all(|c| c.is_ascii_alphanumeric() || "._-".contains(c))
    };
    if !ok(owner) || !ok(name) {
        return Err(format!("not a GitHub repository: {s:?}"));
    }
    Ok(format!("{owner}/{name}"))
}

/// A branch name made only of characters that are safe in a shell word.
fn parse_branch(s: &str) -> Result<String, String> {
    let ok = !s.is_empty()
        && !s.starts_with('-')
        && !s.starts_with('/')
        && !s.ends_with('/')
        && !s.contains("..")
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || "._/-".contains(c));
    if ok {
        Ok(s.to_owned())
    } else {
        Err(format!("unsupported branch name: {s:?}"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repo_forms() {
        for s in [
            "owner/repo",
            "https://github.com/owner/repo",
            "https://github.com/owner/repo.git",
            "https://github.com/owner/repo/",
            "https://github.com/owner/repo/tree/main/src",
            "github.com/owner/repo",
            "git@github.com:owner/repo.git",
            "  owner/repo  ",
        ] {
            assert_eq!(parse_repo(s).as_deref(), Ok("owner/repo"), "{s}");
        }
        assert_eq!(
            parse_repo("My-Org/my_repo.rs").as_deref(),
            Ok("My-Org/my_repo.rs")
        );
    }

    #[test]
    fn repo_rejects() {
        for s in [
            "",
            "repo",
            "owner/",
            "/repo",
            "owner/repo;rm -rf ~",
            "owner/$(id)",
            "../repo",
            "owner/..",
            "-o/repo",
            "https://gitlab.com/owner/repo",
        ] {
            assert!(parse_repo(s).is_err(), "{s}");
        }
    }

    #[test]
    fn branches() {
        for s in ["main", "release/1.2", "feat_x-y.z"] {
            assert_eq!(parse_branch(s).as_deref(), Ok(s));
        }
        for s in ["", "-x", "/a", "a/", "a..b", "a b", "a;b", "$(id)", "a`b`"] {
            assert!(parse_branch(s).is_err(), "{s}");
        }
    }

    #[test]
    fn forwarded_args_round_trip() {
        let cmd = Cmd::Add {
            repo: "o/r".into(),
            base: Some("dev".into()),
        };
        assert_eq!(cmd.to_args(), ["add", "o/r", "--base", "dev"]);
        let cmd = Cmd::Run {
            repo: "o/r".into(),
            base: None,
        };
        assert_eq!(cmd.to_args(), ["run", "o/r"]);
        let parsed = Cli::try_parse_from(
            std::iter::once("mutq".to_owned()).chain(Cmd::Cancel { id: 7 }.to_args()),
        )
        .unwrap();
        assert!(matches!(parsed.command, Cmd::Cancel { id: 7 }));
    }
}
