//! The declared app list, as default.nix serializes apps.nix.

use std::collections::BTreeMap;

use anyhow::{Context, Result};
use regex::{Regex, RegexBuilder};
use serde::Deserialize;

/// Embedded at build time (build.rs).
const MANIFEST_JSON: &str = include_str!(concat!(env!("OUT_DIR"), "/manifest.json"));
pub const DSC_TEXT: &str = include_str!(concat!(env!("OUT_DIR"), "/configuration.winget"));
/// False for a plain `cargo build` without WINDOWS_APPS_DATA.
pub const EMBEDDED: bool = cfg!(embedded_data);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Source {
    Winget,
    Msstore,
    Scoop,
    Direct,
    Manual,
    /// Removals only: an MSI product found through the Uninstall keys.
    Registry,
}

impl Source {
    pub fn label(self) -> &'static str {
        match self {
            Source::Winget => "winget",
            Source::Msstore => "msstore",
            Source::Scoop => "scoop",
            Source::Direct => "direct",
            Source::Manual => "manual",
            Source::Registry => "registry",
        }
    }
}

/// One entry of `apps` or `remove`.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct App {
    pub name: String,
    pub source: Source,
    #[serde(default)]
    pub id: Option<String>,
    #[serde(default, deserialize_with = "regexes")]
    pub detect: Vec<Regex>,
    #[serde(default)]
    pub paths: Vec<String>,
    #[serde(default)]
    pub note: Option<String>,
    /// Scoop: the lower-cased directory under `scoop\apps`.
    #[serde(default)]
    pub scoop_name: Option<String>,
    /// Direct: the pinned installer.
    #[serde(default)]
    pub url: Option<String>,
    #[serde(default)]
    pub sha256: Option<String>,
    #[serde(default)]
    pub args: Option<String>,
    #[serde(default)]
    pub elevated: bool,
}

impl App {
    /// `[source] Name (id)`, as the reports print it.
    pub fn label(&self) -> String {
        match &self.id {
            Some(id) => format!("[{}] {} ({id})", self.source.label(), self.name),
            None => format!("[{}] {}", self.source.label(), self.name),
        }
    }
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Manifest {
    pub apps: Vec<App>,
    pub remove: Vec<App>,
    #[serde(deserialize_with = "regexes")]
    pub ignore: Vec<Regex>,
    #[serde(deserialize_with = "regexes")]
    pub ignore_keys: Vec<Regex>,
    pub scoop_buckets: BTreeMap<String, String>,
}

impl Manifest {
    pub fn embedded() -> Result<Self> {
        Self::parse(MANIFEST_JSON).context("embedded manifest.json")
    }

    pub fn parse(json: &str) -> Result<Self> {
        Ok(serde_json::from_str(json)?)
    }

    pub fn apps_from(&self, source: Source) -> impl Iterator<Item = &App> {
        self.apps.iter().filter(move |a| a.source == source)
    }
}

/// The patterns apps.nix writes are .NET regexes matched with PowerShell's
/// `-match`: case-insensitive. Everything they use is in the `regex` syntax.
fn regexes<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Vec<Regex>, D::Error> {
    let raw = Vec::<String>::deserialize(d)?;
    raw.iter()
        .map(|p| {
            RegexBuilder::new(p)
                .case_insensitive(true)
                .build()
                .map_err(|e| serde::de::Error::custom(format!("pattern {p:?}: {e}")))
        })
        .collect()
}

pub fn any_match(text: &str, patterns: &[Regex]) -> bool {
    patterns.iter().any(|p| p.is_match(text))
}
