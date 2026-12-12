//! windows-apps: install and drift-check the Windows apps declared in
//! packages/windows-apps/apps.nix. The list and the WinGet configuration are
//! embedded at build time; see docs/windows.md.

// Much of the program is only reachable on Windows (sys.rs); checked there by
// the cross build.
#![cfg_attr(not(windows), allow(dead_code))]

mod apply;
mod drift;
mod inventory;
mod manifest;
mod sys;

use std::path::PathBuf;
use std::process::ExitCode;

use anstream::{eprintln, println};
use anstyle::{AnsiColor, Style};
use anyhow::{Result, bail};
use clap::{Parser, Subcommand};

use crate::inventory::{existing_path, find_app};
use crate::manifest::{DSC_TEXT, EMBEDDED, Manifest};

#[derive(Parser)]
#[command(version, about = "Install and drift-check the Windows apps declared in apps.nix")]
struct Cli {
    #[command(subcommand)]
    command: Cmd,
}

#[derive(Subcommand)]
enum Cmd {
    /// Install whatever is missing, tier by tier, and uninstall what apps.nix
    /// marks for removal. Run from a non-elevated terminal; it asks for UAC
    /// where an install needs it.
    Apply {
        /// Steps to leave out (repeat or comma-separate).
        #[arg(long, value_enum, value_delimiter = ',')]
        skip: Vec<apply::Step>,
    },
    /// Compare what is installed with apps.nix; changes nothing. Exits 1 on drift.
    Drift {
        /// Skip `winget export` (faster; registry, AppX and Scoop only).
        #[arg(long)]
        no_winget: bool,
    },
    /// List the declared apps and whether each is installed.
    List,
    /// Print the embedded WinGet configuration, or write it to a file
    /// (for `winget configure validate -f FILE`).
    Dsc {
        #[arg(long, short)]
        out: Option<PathBuf>,
    },
    /// Used by `apply`: the elevated MSI uninstall step.
    #[command(hide = true)]
    MsiUninstall { products: Vec<String> },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    match run(cli.command) {
        Ok(true) => ExitCode::SUCCESS,
        Ok(false) => ExitCode::from(1),
        Err(e) => {
            eprintln!("{}error:{} {e:#}", Style::new().fg_color(Some(AnsiColor::Red.into())).bold().render(), anstyle::Reset.render());
            ExitCode::from(2)
        }
    }
}

fn run(cmd: Cmd) -> Result<bool> {
    match cmd {
        Cmd::Dsc { out } => {
            match out {
                Some(path) => std::fs::write(&path, DSC_TEXT)?,
                None => print!("{DSC_TEXT}"),
            }
            Ok(true)
        }
        Cmd::MsiUninstall { products } => apply::msi_uninstall(&products),
        Cmd::Apply { skip } => apply::run(&load()?, &skip),
        Cmd::Drift { no_winget } => drift::run(&load()?, !no_winget),
        Cmd::List => {
            let m = load()?;
            let inv = sys::inventory();
            for app in &m.apps {
                let state = if find_app(app, &inv, &existing_path).is_empty() { "MISSING  " } else { "installed" };
                println!("  {state} {}", app.label());
            }
            Ok(true)
        }
    }
}

fn load() -> Result<Manifest> {
    if !cfg!(windows) {
        bail!("this command only works on Windows");
    }
    if !EMBEDDED {
        bail!("built without the app list (WINDOWS_APPS_DATA); build it with `nix build /etc/nixos#windows-apps`");
    }
    Manifest::embedded()
}

fn styled(color: AnsiColor, text: &str) {
    let s = Style::new().fg_color(Some(color.into())).bold();
    println!("{}{text}{}", s.render(), s.render_reset());
}

pub fn header(text: &str) {
    styled(AnsiColor::Cyan, &format!("== {text}"));
}

pub fn section(text: &str) {
    println!();
    styled(AnsiColor::Yellow, &format!("{text}:"));
}

pub fn error_header(text: &str) {
    styled(AnsiColor::Red, &format!("== {text}"));
}

pub fn success(text: &str) {
    styled(AnsiColor::Green, text);
}

pub fn warn(text: &str) {
    let s = Style::new().fg_color(Some(AnsiColor::Yellow.into()));
    eprintln!("{}warning:{} {text}", s.render(), s.render_reset());
}
