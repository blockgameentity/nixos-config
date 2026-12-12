//! One queued job: clone, mutation-test, let Claude Code fix the tests,
//! mutation-test again, open a pull request.
//!
//! The work tree is deleted after a job that finishes (PR opened, or nothing
//! to change) and kept after one that fails, so it can be inspected. The
//! reports are copied to ~/mutq/reports either way.

use std::fs;
use std::path::PathBuf;
use std::process::Command;

use anyhow::{Context, Result, bail};

use crate::profile::Profile;
use crate::runner::{Paths, Runner};

const PROMPT: &str = include_str!("prompt.md");

/// What Claude may do without asking, which in print mode means at all.
/// Read-only shell commands are allowed by Claude Code itself; everything
/// else, git and network tools included, is refused. Committing, pushing and
/// opening the PR are done here, not by the model.
const ALLOWED_TOOLS: &[&str] = &[
    "Read",
    "Glob",
    "Grep",
    "Edit",
    "MultiEdit",
    "Write",
    "TodoWrite",
    "Bash(cargo *)",
];

/// Which part of the repo a job covers.
#[derive(Default, Clone)]
pub struct Scope {
    pub packages: Vec<String>,
    /// cargo-mutants `--shard K/N`.
    pub shard: Option<(u32, u32)>,
    /// Workspace directory inside the repo (overrides the profile's).
    pub dir: Option<String>,
    /// Stop before committing; keep the work tree.
    pub no_pr: bool,
}

impl Scope {
    /// Arguments that select the mutants, for every cargo-mutants run.
    fn package_args(&self) -> Vec<String> {
        self.packages
            .iter()
            .flat_map(|p| ["-p".to_owned(), p.clone()])
            .collect()
    }

    /// "ew-api, shard 2/6" or "" for a whole repo.
    fn describe(&self) -> String {
        let mut parts: Vec<String> = self.packages.clone();
        if let Some((k, n)) = self.shard {
            parts.push(format!("shard {k}/{n}"));
        }
        parts.join(", ")
    }
}

#[derive(Default, Clone, Copy)]
struct Counts {
    caught: usize,
    missed: usize,
    timeout: usize,
    unviable: usize,
}

struct Job {
    repo: String,
    scope: Scope,
    profile: Profile,
    work: PathBuf,
    /// The workspace being tested: the work tree, or `dir` inside it.
    krate: PathBuf,
    root: PathBuf,
    name: String,
    reports: PathBuf,
    token: String,
    nix_config: String,
    jobs: String,
    runner: Option<Runner>,
}

pub fn run(repo: &str, base: Option<&str>, scope: Scope) -> Result<()> {
    let home = PathBuf::from(std::env::var("HOME").context("HOME is not set")?);
    let root = std::env::var_os("MUTQ_DIR").map_or_else(|| home.join("mutq"), PathBuf::from);
    let stamp = capture(Command::new("date").arg("+%Y%m%d-%H%M%S"))?;
    let mut name = format!("{}-{stamp}", repo.replace('/', "__"));
    if let Some((k, _)) = scope.shard {
        name.push_str(&format!("-s{k}"));
    }
    let profile = Profile::find(repo)?;
    let dir = scope.dir.clone().or_else(|| profile.dir.clone());
    if let Some(d) = &dir
        && (d.starts_with('/') || d.split('/').any(|c| c == ".."))
    {
        bail!("dir must be a relative path inside the repo: {d:?}");
    }
    let work = root.join("work").join(&name);
    let krate = dir.as_ref().map_or_else(|| work.clone(), |d| work.join(d));
    let reports = root.join("reports").join(&name);
    fs::create_dir_all(&reports)?;

    // gh's token: for private flake inputs in a dev shell, and for private git
    // dependencies when cargo runs in a container. git on the host
    // authenticates through gh's credential helper (home/shared.nix).
    let token = capture(Command::new("gh").args(["auth", "token"]))
        .context("gh is not logged in on this machine; run `gh auth login` once")?;
    let mut nix_config = std::env::var("NIX_CONFIG").unwrap_or_default();
    nix_config.push_str(&format!("\naccess-tokens = github.com={token}\n"));

    let mut job = Job {
        repo: repo.to_owned(),
        scope,
        profile,
        work,
        krate,
        root,
        name,
        reports,
        token,
        nix_config,
        jobs: std::env::var("MUTQ_JOBS").unwrap_or_else(|_| "4".into()),
        runner: None,
    };
    let result = job.go(base, &stamp);
    // Containers go before the work tree they mount.
    job.runner = None;
    match result {
        Ok(()) if job.scope.no_pr => {
            println!("work tree kept at {}", job.work.display());
            Ok(())
        }
        Ok(()) => {
            let _ = fs::remove_dir_all(&job.work);
            Ok(())
        }
        Err(e) => {
            job.save_reports();
            Err(e.context(format!("work tree kept at {}", job.work.display())))
        }
    }
}

impl Job {
    fn go(&mut self, base: Option<&str>, stamp: &str) -> Result<()> {
        step(&format!("cloning {}", self.repo));
        let work = self.work.to_str().context("non-UTF-8 work path")?;
        check(Command::new("gh").args(["repo", "clone", &self.repo, work, "--", "--quiet"]))?;
        if let Some(b) = base {
            check(&mut self.git(&["checkout", "--quiet", b]))?;
        }
        // Vendored C/C++ sources are often submodules (gh does not clone them).
        check(&mut self.git(&["submodule", "update", "--init", "--recursive", "--quiet"]))?;
        let base = capture(&mut self.git(&["rev-parse", "--abbrev-ref", "HEAD"]))?;
        if !self.krate.join("Cargo.toml").exists() {
            bail!(
                "{} has no Cargo.toml in {}",
                self.repo,
                self.krate.display()
            );
        }
        // Reports live in the tree for Claude to read; never commit them.
        let exclude = self.work.join(".git/info/exclude");
        let mut ex = fs::read_to_string(&exclude).unwrap_or_default();
        ex.push_str("\n.mutq/\n");
        fs::write(&exclude, ex)?;
        // cargo mutants creates its --output directory but not the parent.
        fs::create_dir_all(self.krate.join(".mutq"))?;
        let branch = match self.scope.shard {
            Some((k, _)) => format!("mutq/{stamp}-s{k}"),
            None => format!("mutq/{stamp}"),
        };
        check(&mut self.git(&["switch", "--quiet", "-c", &branch]))?;

        if self.profile.container.is_some() || !self.profile.services.is_empty() {
            step("starting containers");
        }
        let shell = if self.profile.container.is_none() {
            self.dev_shell()?
        } else {
            Vec::new()
        };
        let at = Paths {
            job: &self.name,
            work: &self.work,
            krate: &self.krate,
            root: &self.root,
        };
        self.runner = Some(Runner::start(
            &self.profile,
            &at,
            &self.token,
            shell,
            vec![("NIX_CONFIG".into(), self.nix_config.clone())],
        )?);

        step("cargo mutants (before)");
        let before = self.mutants("before")?;
        println!("{}", before.line());
        if before.missed == 0 && before.caught == 0 {
            step("no viable mutants in scope; nothing to do");
            self.save_reports();
            return Ok(());
        }

        step("claude");
        self.claude(&base, &branch, before)?;

        let changes = capture(&mut self.git(&["status", "--porcelain"]))?;
        if changes.is_empty() {
            step("no changes; nothing to open a PR for");
            self.save_reports();
            return Ok(());
        }
        println!("{changes}");

        step("cargo mutants (after)");
        let after = self.mutants("after")?;
        println!("before: {}\nafter:  {}", before.line(), after.line());

        if self.scope.no_pr {
            step("--no-pr: stopping before the commit");
            self.save_reports();
            return Ok(());
        }
        step("pull request");
        let body = self.pr_body(&base, before, after);
        let body_file = self.reports.join("pr.md");
        fs::write(&body_file, body)?;
        check(&mut self.git(&["add", "--all"]))?;
        let scope = self.scope.describe();
        let suffix = if scope.is_empty() {
            String::new()
        } else {
            format!(" ({scope})")
        };
        let msg = format!(
            "test: tighten tests against cargo-mutants{suffix}\n\nMissed mutants: {} -> {} (caught {} -> {}).",
            before.missed, after.missed, before.caught, after.caught
        );
        check(&mut self.git(&["commit", "--quiet", "-m", &msg]))?;
        check(&mut self.git(&["push", "--quiet", "-u", "origin", &branch]))?;
        let title = format!("Tighten tests against cargo-mutants{suffix}");
        let mut pr = Command::new("gh");
        pr.current_dir(&self.work)
            .args([
                "pr", "create", "--repo", &self.repo, "--base", &base, "--head", &branch,
            ])
            .args(["--title", &title, "--body-file"])
            .arg(&body_file);
        // More survivors than before means a removed test was load-bearing.
        if after.missed > before.missed {
            pr.arg("--draft");
        }
        check(&mut pr)?;
        self.save_reports();
        Ok(())
    }

    fn runner(&self) -> &Runner {
        self.runner.as_ref().expect("runner started")
    }

    /// The repo's own toolchain, when its flake has a default dev shell.
    fn dev_shell(&self) -> Result<Vec<String>> {
        if !self.work.join("flake.nix").exists() {
            return Ok(Vec::new());
        }
        let system = format!(
            "{}-{}",
            std::env::consts::ARCH,
            std::env::consts::OS.replace("macos", "darwin")
        );
        let attr = format!(".#devShells.{system}");
        let out = Command::new("nix")
            .current_dir(&self.work)
            .env("NIX_CONFIG", &self.nix_config)
            .args(["eval", "--json", &attr, "--apply", "s: s ? default"])
            .output()
            .context("running nix")?;
        if out.status.success() && String::from_utf8_lossy(&out.stdout).trim() == "true" {
            step("using the flake's default dev shell");
            let flake = self.work.display().to_string();
            return Ok(vec![
                "nix".into(),
                "develop".into(),
                flake,
                "--command".into(),
            ]);
        }
        Ok(Vec::new())
    }

    fn git(&self, args: &[&str]) -> Command {
        let mut c = Command::new("git");
        c.current_dir(&self.work).args(args);
        c
    }

    /// cargo-mutants arguments shared by both passes and Claude's checks.
    fn mutants_args(&self) -> Vec<String> {
        let mut a = self.profile.args.clone();
        a.extend(self.scope.package_args());
        // nextest when the repo is set up for it, unless its mutants.toml
        // already chooses.
        if self.krate.join(".config/nextest.toml").exists()
            && !self.krate.join(".cargo/mutants.toml").exists()
        {
            a.extend(["--test-tool".into(), "nextest".into()]);
        }
        a
    }

    fn mutants(&self, label: &str) -> Result<Counts> {
        let out = format!(".mutq/{label}");
        let mut argv: Vec<String> = [
            "mutants", "--jobs", &self.jobs, "--output", &out, "--colors", "never",
        ]
        .map(String::from)
        .to_vec();
        argv.extend(self.mutants_args());
        if let Some((k, n)) = self.scope.shard {
            argv.extend(["--shard".into(), format!("{k}/{n}")]);
        }
        let argv: Vec<&str> = argv.iter().map(String::as_str).collect();
        let status = self
            .runner()
            .cargo(&self.krate, &argv)
            .status()
            .context("running cargo mutants")?;
        // 0 all caught, 2 some missed, 3 some timed out; 4 the unmutated tree
        // already fails its tests.
        match status.code() {
            Some(0 | 2 | 3) => {}
            Some(4) => bail!("the tests fail before any mutation ({label}); fix them first"),
            _ => bail!("cargo mutants ({label}) failed: {status}"),
        }
        let dir = self.krate.join(&out).join("mutants.out");
        let lines = |f: &str| {
            fs::read_to_string(dir.join(f))
                .map_or(0, |s| s.lines().filter(|l| !l.is_empty()).count())
        };
        Ok(Counts {
            caught: lines("caught.txt"),
            missed: lines("missed.txt"),
            timeout: lines("timeout.txt"),
            unviable: lines("unviable.txt"),
        })
    }

    fn claude(&self, base: &str, branch: &str, before: Counts) -> Result<()> {
        let scope = match self.scope.describe() {
            s if s.is_empty() => "the whole workspace".to_owned(),
            s => s,
        };
        let mut extra = self.mutants_args().join(" ");
        if !extra.is_empty() {
            extra.insert(0, ' ');
        }
        let place = if self.krate == self.work {
            "the repository root".to_owned()
        } else {
            format!(
                "`{}` (the workspace root, inside the repository)",
                self.krate.display()
            )
        };
        let cargo_note = if self.runner().in_container() {
            "`cargo` runs inside the project's build container (same paths, offline: \
             only already-fetched crates are available)."
        } else {
            "`cargo` runs on the host."
        };
        let prompt = PROMPT
            .replace("{repo}", &self.repo)
            .replace("{base}", base)
            .replace("{branch}", branch)
            .replace("{scope}", &scope)
            .replace("{place}", &place)
            .replace("{cargo_note}", cargo_note)
            .replace("{mutants_args}", &extra)
            .replace("{jobs}", &self.jobs)
            .replace("{caught}", &before.caught.to_string())
            .replace("{missed}", &before.missed.to_string())
            .replace("{timeout}", &before.timeout.to_string())
            .replace("{unviable}", &before.unviable.to_string());
        let claude = std::env::var("MUTQ_CLAUDE").unwrap_or_else(|_| "claude".into());
        let work = self.work.to_str().context("non-UTF-8 work path")?;
        let mut argv = vec![
            claude.as_str(),
            "-p",
            "--permission-mode",
            "acceptEdits",
            "--output-format",
            "text",
        ];
        // Claude starts in the workspace; the rest of the repo stays editable.
        if self.krate != self.work {
            argv.extend(["--add-dir", work]);
        }
        argv.push("--allowedTools");
        argv.extend(ALLOWED_TOOLS);
        let mut child = self
            .runner()
            .host(&self.krate, &argv)
            .stdin(std::process::Stdio::piped())
            .spawn()
            .context("starting claude")?;
        // The prompt goes in on stdin: --allowedTools takes every word after it.
        {
            use std::io::Write;
            let mut stdin = child.stdin.take().context("claude stdin")?;
            stdin.write_all(prompt.as_bytes())?;
        }
        let status = child.wait()?;
        if !status.success() {
            bail!("claude exited with {status}");
        }
        Ok(())
    }

    fn pr_body(&self, base: &str, before: Counts, after: Counts) -> String {
        let summary = fs::read_to_string(self.krate.join(".mutq/summary.md"))
            .unwrap_or_else(|_| "_Claude wrote no summary; see the diff._".into());
        let missed = fs::read_to_string(self.krate.join(".mutq/after/mutants.out/missed.txt"))
            .unwrap_or_default();
        let mut missed_lines: Vec<&str> = missed.lines().collect();
        let more = missed_lines.len().saturating_sub(200);
        missed_lines.truncate(200);
        let scope = match self.scope.describe() {
            s if s.is_empty() => String::new(),
            s => format!(" ({s})"),
        };
        let row = |n: &str, b: usize, a: usize| format!("| {n} | {b} | {a} |\n");
        let mut s = format!(
            "A [cargo-mutants](https://mutants.rs) pass over `{base}`{scope}: tests added or \
             strengthened where a mutant survived, tests that catch nothing removed where safe.\n\n\
             | | before | after |\n|---|---:|---:|\n"
        );
        s += &row("caught", before.caught, after.caught);
        s += &row("missed", before.missed, after.missed);
        s += &row("timeout", before.timeout, after.timeout);
        s += &row("unviable", before.unviable, after.unviable);
        if after.missed > before.missed {
            s += "\n**More mutants survive than before**, so this is a draft: a removed test \
                  was catching something.\n";
        }
        s += "\n";
        s += summary.trim();
        s += "\n";
        if !missed_lines.is_empty() {
            s += "\n<details><summary>Mutants still missed</summary>\n\n```\n";
            s += &missed_lines.join("\n");
            if more > 0 {
                s += &format!("\n... and {more} more");
            }
            s += "\n```\n</details>\n";
        }
        s
    }

    /// Keep the small text reports; the work tree is too big to keep around.
    fn save_reports(&self) {
        let mutq = self.krate.join(".mutq");
        let _ = fs::copy(mutq.join("summary.md"), self.reports.join("summary.md"));
        for label in ["before", "after"] {
            let from = mutq.join(label).join("mutants.out");
            let to = self.reports.join(label);
            for f in [
                "caught.txt",
                "missed.txt",
                "timeout.txt",
                "unviable.txt",
                "outcomes.json",
            ] {
                if from.join(f).exists() {
                    let _ = fs::create_dir_all(&to);
                    let _ = fs::copy(from.join(f), to.join(f));
                }
            }
        }
    }
}

impl Counts {
    fn line(&self) -> String {
        format!(
            "{} caught, {} missed, {} timeout, {} unviable",
            self.caught, self.missed, self.timeout, self.unviable
        )
    }
}

fn step(msg: &str) {
    println!("\n==> {msg}");
}

fn check(c: &mut Command) -> Result<()> {
    let status = c
        .status()
        .with_context(|| format!("running {:?}", c.get_program()))?;
    if !status.success() {
        bail!(
            "{:?} {:?} failed: {status}",
            c.get_program(),
            c.get_args().take(3).collect::<Vec<_>>()
        );
    }
    Ok(())
}

fn capture(c: &mut Command) -> Result<String> {
    let out = c
        .output()
        .with_context(|| format!("running {:?}", c.get_program()))?;
    if !out.status.success() {
        bail!(
            "{:?} failed: {}",
            c.get_program(),
            String::from_utf8_lossy(&out.stderr).trim()
        );
    }
    Ok(String::from_utf8(out.stdout)?.trim().to_owned())
}
