// Embeds the app list and the WinGet configuration that default.nix generates
// from apps.nix. Nix points WINDOWS_APPS_DATA at a directory holding
// manifest.json and configuration.winget; without it (a plain `cargo check` or
// `cargo test` while editing) an empty list is embedded and the binary refuses
// to run apply/drift.
use std::{env, fs, path::PathBuf};

const EMPTY_MANIFEST: &str =
    r#"{"apps":[],"remove":[],"ignore":[],"ignoreKeys":[],"scoopBuckets":{}}"#;

fn main() {
    println!("cargo::rerun-if-env-changed=WINDOWS_APPS_DATA");
    println!("cargo::rustc-check-cfg=cfg(embedded_data)");
    let out = PathBuf::from(env::var_os("OUT_DIR").expect("OUT_DIR"));
    match env::var_os("WINDOWS_APPS_DATA") {
        Some(dir) => {
            let dir = PathBuf::from(dir);
            for name in ["manifest.json", "configuration.winget"] {
                let src = dir.join(name);
                println!("cargo::rerun-if-changed={}", src.display());
                fs::copy(&src, out.join(name))
                    .unwrap_or_else(|e| panic!("WINDOWS_APPS_DATA: cannot read {name}: {e}"));
            }
            println!("cargo::rustc-cfg=embedded_data");
        }
        None => {
            fs::write(out.join("manifest.json"), EMPTY_MANIFEST).unwrap();
            fs::write(out.join("configuration.winget"), "").unwrap();
        }
    }
}
