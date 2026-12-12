//! mutq: queue cargo-mutants passes on the server, let Claude Code fix the
//! tests from the results, and open a pull request. See docs/mutq.md.
//!
//! The same binary runs everywhere. On the server (MUTQ_LOCAL set by
//! home/mutq.nix) it talks to pueue directly; anywhere else it forwards the
//! command to the server over Tailscale SSH.

mod job;
mod profile;
mod runner;

use std::process::{Command, ExitCode, Stdio};

use anyhow::{Context, Result, bail};
use clap::{Args, Parser, Subcommand};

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

/// What to test. Every value is validated: the command line travels through
/// the server's login shell and pueue's `sh -c`.
#[derive(Args, Clone, Debug, PartialEq)]
struct Target {
    /// OWNER/REPO or any github.com URL of it.
    #[arg(value_parser = parse_repo)]
    repo: String,
    /// Branch to test and open the PR against (default: the repo's default branch).
    #[arg(long, value_parser = parse_path)]
    base: Option<String>,
    /// Only these packages (`cargo mutants -p`); repeat for several.
    #[arg(short = 'p', long = "package", value_parser = parse_package)]
    packages: Vec<String>,
    /// Workspace directory inside the repo (default: the repo's profile, or the root).
    #[arg(long, value_parser = parse_path)]
    dir: Option<String>,
    /// Stop after the second cargo-mutants pass: no commit, no push, no pull
    /// request; the work tree is kept for a look.
    #[arg(long)]
    no_pr: bool,
}

impl Target {
    fn to_args(&self) -> Vec<String> {
        let mut v = vec![self.repo.clone()];
        if let Some(b) = &self.base {
            v.extend(["--base".into(), b.clone()]);
        }
        for p in &self.packages {
            v.extend(["-p".into(), p.clone()]);
        }
        if let Some(d) = &self.dir {
            v.extend(["--dir".into(), d.clone()]);
        }
        if self.no_pr {
            v.push("--no-pr".into());
        }
        v
    }
}

#[derive(Subcommand)]
enum Cmd {
    /// Queue a repository.
    Add {
        #[command(flatten)]
        target: Target,
        /// Split the mutants into N jobs (cargo-mutants shards), each with its
        /// own pull request. For workspaces too big for one sitting.
        #[arg(long, default_value_t = 1, value_parser = clap::value_parser!(u32).range(1..=64))]
        shards: u32,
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
        #[command(flatten)]
        target: Target,
        /// Only shard K of N (0-based), as `cargo mutants --shard K/N`.
        #[arg(long, value_parser = parse_shard)]
        shard: Option<(u32, u32)>,
    },
}

impl Cmd {
    /// The command line again, from validated values only.
    fn to_args(&self) -> Vec<String> {
        match self {
            Cmd::Add { target, shards } => {
                let mut v = vec!["add".to_owned()];
                v.extend(target.to_args());
                if *shards > 1 {
                    v.extend(["--shards".into(), shards.to_string()]);
                }
                v
            }
            Cmd::Run { target, shard } => {
                let mut v = vec!["run".to_owned()];
                v.extend(target.to_args());
                if let Some((k, n)) = shard {
                    v.extend(["--shard".into(), format!("{k}/{n}")]);
                }
                v
            }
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
        Cmd::Add { target, shards } => add(target, *shards),
        Cmd::Run { target, shard } => {
            let scope = job::Scope {
                packages: target.packages.clone(),
                shard: *shard,
                dir: target.dir.clone(),
                no_pr: target.no_pr,
            };
            job::run(&target.repo, target.base.as_deref(), scope).map(|()| ExitCode::SUCCESS)
        }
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

fn add(target: &Target, shards: u32) -> Result<ExitCode> {
    // Fail now, not hours later in the queue, if the server cannot see the repo.
    let out = Command::new("gh")
        .args([
            "repo",
            "view",
            &target.repo,
            "--json",
            "nameWithOwner",
            "-q",
            ".nameWithOwner",
        ])
        .output()
        .context("running gh (is it logged in on the server? `gh auth login`)")?;
    if !out.status.success() {
        bail!(
            "cannot access {} on GitHub: {}",
            target.repo,
            String::from_utf8_lossy(&out.stderr).trim()
        );
    }
    let mut target = target.clone();
    target.repo = String::from_utf8(out.stdout)?.trim().to_owned();

    // Created on first use; an existing group (and any parallel limit set on it
    // by hand) is left as it is.
    let _ = Command::new("pueue")
        .args(["group", "add", GROUP, "--parallel", "1"])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();

    let home = std::env::var("HOME").context("HOME is not set")?;
    let mut ids = Vec::new();
    for k in 0..shards {
        let shard = (shards > 1).then_some((k, shards));
        let task = Cmd::Run {
            target: target.clone(),
            shard,
        };
        let mut label = target.repo.clone();
        if !target.packages.is_empty() {
            label.push_str(&format!(" {}", target.packages.join(",")));
        }
        if let Some((k, n)) = shard {
            label.push_str(&format!(" {k}/{n}"));
        }
        let out = Command::new("pueue")
            .args([
                "add",
                "--print-task-id",
                "--group",
                GROUP,
                "--label",
                &label,
            ])
            .args(["--working-directory", &home, "--", "mutq"])
            .args(task.to_args())
            .output()
            .context("running pueue")?;
        if !out.status.success() {
            bail!(
                "pueue add failed: {}",
                String::from_utf8_lossy(&out.stderr).trim()
            );
        }
        let id = String::from_utf8_lossy(&out.stdout).trim().to_owned();
        println!("queued #{id}: {label}");
        ids.push(id);
    }
    let id = &ids[0];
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

/// A branch name or a relative directory, made only of characters that are
/// safe in a shell word.
fn parse_path(s: &str) -> Result<String, String> {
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
        Err(format!("unsupported name: {s:?}"))
    }
}

/// A cargo package name.
fn parse_package(s: &str) -> Result<String, String> {
    let ok = !s.is_empty()
        && !s.starts_with('-')
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || "_-".contains(c));
    if ok {
        Ok(s.to_owned())
    } else {
        Err(format!("not a package name: {s:?}"))
    }
}

/// `K/N` with K < N.
fn parse_shard(s: &str) -> Result<(u32, u32), String> {
    let err = || format!("expected K/N with 0 <= K < N, got {s:?}");
    let (k, n) = s.split_once('/').ok_or_else(err)?;
    let (k, n): (u32, u32) = (k.parse().map_err(|_| err())?, n.parse().map_err(|_| err())?);
    if k < n { Ok((k, n)) } else { Err(err()) }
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
    fn paths() {
        for s in ["main", "release/1.2", "feat_x-y.z", "src-tauri"] {
            assert_eq!(parse_path(s).as_deref(), Ok(s));
        }
        for s in [
            "", "-x", "/a", "a/", "a..b", "../x", "a b", "a;b", "$(id)", "a`b`",
        ] {
            assert!(parse_path(s).is_err(), "{s}");
        }
    }

    #[test]
    fn packages() {
        for s in ["ew-api", "ew_db", "x1"] {
            assert_eq!(parse_package(s).as_deref(), Ok(s));
        }
        for s in ["", "-p", "a/b", "a b", "a;b", "a.b"] {
            assert!(parse_package(s).is_err(), "{s}");
        }
    }

    #[test]
    fn shards() {
        assert_eq!(parse_shard("0/6"), Ok((0, 6)));
        assert_eq!(parse_shard("5/6"), Ok((5, 6)));
        for s in ["6/6", "1/0", "x/2", "1", "1/2/3", "-1/2"] {
            assert!(parse_shard(s).is_err(), "{s}");
        }
    }

    /// Whatever is forwarded or queued parses back to the same command.
    #[test]
    fn args_round_trip() {
        let target = Target {
            repo: "o/r".into(),
            base: Some("dev".into()),
            packages: vec!["a".into(), "b-c".into()],
            dir: Some("src-tauri".into()),
            no_pr: true,
        };
        let cmds = [
            Cmd::Add {
                target: target.clone(),
                shards: 6,
            },
            Cmd::Add {
                target: Target {
                    repo: "o/r".into(),
                    base: None,
                    packages: vec![],
                    dir: None,
                    no_pr: false,
                },
                shards: 1,
            },
            Cmd::Run {
                target: target.clone(),
                shard: Some((2, 6)),
            },
            Cmd::Cancel { id: 7 },
        ];
        for cmd in cmds {
            let args = cmd.to_args();
            let parsed =
                Cli::try_parse_from(std::iter::once("mutq".to_owned()).chain(args.clone()))
                    .unwrap_or_else(|e| panic!("{args:?}: {e}"));
            assert_eq!(parsed.command.to_args(), args);
        }
        assert_eq!(
            Cmd::Run {
                target,
                shard: Some((2, 6))
            }
            .to_args(),
            [
                "run",
                "o/r",
                "--base",
                "dev",
                "-p",
                "a",
                "-p",
                "b-c",
                "--dir",
                "src-tauri",
                "--no-pr",
                "--shard",
                "2/6"
            ]
        );
    }
}
