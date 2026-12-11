use std::{
    env,
    error::Error,
    fs, io,
    path::{Path, PathBuf},
    process::Command,
};

type BuildResult<T> = Result<T, Box<dyn Error>>;

fn main() -> BuildResult<()> {
    tauri_build::build();
    if env::var("CARGO_CFG_TARGET_OS")? == "macos" {
        build_translation_bridge()?;
    }
    Ok(())
}

fn output(command: &mut Command) -> BuildResult<String> {
    let result = command.output()?;
    if !result.status.success() {
        return Err(io::Error::other(format!(
            "{command:?} failed ({}):\n{}",
            result.status,
            String::from_utf8_lossy(&result.stderr)
        ))
        .into());
    }
    Ok(String::from_utf8(result.stdout)?.trim().to_owned())
}

fn build_translation_bridge() -> BuildResult<()> {
    const SOURCE: &str = "src/reader_translation/TranslationBridge.swift";
    const LIBRARY: &str = "aexus_reader_translation";
    println!("cargo:rerun-if-changed={SOURCE}");
    for name in ["DEVELOPER_DIR", "SDKROOT", "TAURI_CONFIG"] {
        println!("cargo:rerun-if-env-changed={name}");
    }
    let architecture = match env::var("CARGO_CFG_TARGET_ARCH")?.as_str() {
        "aarch64" => "arm64",
        "x86_64" => "x86_64",
        value => {
            return Err(io::Error::other(format!("Unsupported macOS architecture: {value}")).into())
        }
    };
    // Use the same configured minimum as the bundle, never a higher ambient SDK target.
    let deployment = configured_macos_minimum()?;
    let target = format!("{architecture}-apple-macos{deployment}");
    let sdk = PathBuf::from(output(Command::new("xcrun").args([
        "--sdk",
        "macosx",
        "--show-sdk-path",
    ]))?);
    let compiler = PathBuf::from(output(Command::new("xcrun").args(["--find", "swiftc"]))?);
    let toolchain = compiler
        .parent()
        .and_then(Path::parent)
        .ok_or_else(|| io::Error::other("xcrun returned an invalid Swift compiler path"))?;
    let out = PathBuf::from(
        env::var_os("OUT_DIR").ok_or_else(|| io::Error::other("OUT_DIR is missing"))?,
    );
    let object = out.join("TranslationBridge.o");
    let archive = out.join(format!("lib{LIBRARY}.a"));

    output(
        Command::new(&compiler)
            .args([
                "-parse-as-library",
                "-emit-object",
                "-O",
                "-warnings-as-errors",
            ])
            .args(["-target", &target, "-module-name", "AexusReaderTranslation"])
            .arg("-sdk")
            .arg(&sdk)
            .arg("-module-cache-path")
            .arg(out.join("swift-module-cache"))
            .arg(SOURCE)
            .arg("-o")
            .arg(&object),
    )?;
    output(
        Command::new("xcrun")
            .args(["libtool", "-static", "-o"])
            .arg(&archive)
            .arg(&object),
    )?;

    println!("cargo:rustc-link-search=native={}", out.display());
    println!(
        "cargo:rustc-link-search=native={}",
        toolchain.join("lib/swift/macosx").display()
    );
    println!(
        "cargo:rustc-link-search=native={}",
        sdk.join("usr/lib/swift").display()
    );
    println!("cargo:rustc-link-lib=static={LIBRARY}");
    println!("cargo:rustc-link-arg=-Wl,-weak_framework,Translation");
    println!("cargo:rustc-link-arg=-Wl,-weak_framework,_Translation_SwiftUI");
    println!("cargo:rustc-link-arg=-Wl,-rpath,/usr/lib/swift");
    Ok(())
}

fn configured_macos_minimum() -> BuildResult<String> {
    let mut minimum = None;
    for file in ["tauri.conf.json", "tauri.macos.conf.json"] {
        println!("cargo:rerun-if-changed={file}");
        let config: serde_json::Value = serde_json::from_slice(&fs::read(file)?)?;
        if let Some(value) = config.pointer("/bundle/macOS/minimumSystemVersion") {
            minimum = value.as_str().map(str::to_owned);
        }
    }
    if let Ok(overlay) = env::var("TAURI_CONFIG") {
        let config: serde_json::Value = serde_json::from_str(&overlay)?;
        if let Some(value) = config.pointer("/bundle/macOS/minimumSystemVersion") {
            minimum = value.as_str().map(str::to_owned);
        }
    }
    let minimum = minimum.ok_or_else(|| {
        io::Error::other("An explicit macOS minimumSystemVersion is required for the Swift bridge")
    })?;
    let components: Vec<_> = minimum.split('.').collect();
    if !(2..=3).contains(&components.len())
        || components
            .iter()
            .any(|part| part.is_empty() || !part.bytes().all(|byte| byte.is_ascii_digit()))
    {
        return Err(
            io::Error::other(format!("Invalid macOS minimumSystemVersion: {minimum}")).into(),
        );
    }
    Ok(minimum)
}
