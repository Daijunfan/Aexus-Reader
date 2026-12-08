use anyhow::{ensure, Context, Result};
use serde_json::{Map, Value};

#[derive(Clone, Copy)]
pub struct SnapshotSize {
    pub width: u32,
    pub height: u32,
    pub scale: f64,
}

impl SnapshotSize {
    pub fn from_args(value: &Value) -> Result<Self> {
        fn number(value: &Value) -> Option<f64> {
            value.as_f64().or_else(|| value.as_str()?.parse().ok())
        }
        fn dimension(value: &Value) -> Result<u32> {
            let n = number(value).context("snapshot dimensions must be numeric")?;
            ensure!(
                (1.0..=8192.0).contains(&n) && n.fract() == 0.0,
                "invalid snapshot dimension"
            );
            Ok(n as u32)
        }
        let size = Self {
            width: dimension(&value["width"])?,
            height: dimension(&value["height"])?,
            scale: number(&value["scale"]).context("scale must be numeric")?,
        };
        ensure!(
            (1.0..=3.0).contains(&size.scale),
            "snapshot scale must be between 1 and 3"
        );
        let (w, h) = size.pixels();
        ensure!(
            u64::from(w) * u64::from(h) <= 64 * 1024 * 1024,
            "snapshot exceeds 64 megapixels"
        );
        Ok(size)
    }
    pub fn pixels(self) -> (u32, u32) {
        (
            (f64::from(self.width) * self.scale).round() as u32,
            (f64::from(self.height) * self.scale).round() as u32,
        )
    }
}

pub(super) fn validate(command: &str, args: &Value, fields: &Map<String, Value>) -> Result<()> {
    let required = |key: &str, limit: usize| -> Result<()> {
        ensure!(
            fields
                .get(key)
                .and_then(Value::as_str)
                .is_some_and(|s| !s.trim().is_empty()
                    && s.len() <= limit
                    && !s.chars().any(char::is_control)),
            "invalid or missing {key}"
        );
        Ok(())
    };
    let theme = || -> Result<()> {
        ensure!(
            matches!(
                args["theme"].as_str(),
                Some("lightWhite" | "warmParchment" | "eyeCareGreen" | "softGray" | "darkBlack")
            ),
            "unknown theme"
        );
        Ok(())
    };
    match command {
        "app.reader-tabs" | "app.reload" => {
            ensure!(fields.is_empty(), "{command} takes no arguments")
        }
        "app.select-reader-doc" | "app.close-reader-doc" => {
            ensure!(fields.len() == 1, "{command} requires only documentID");
            required("documentID", 256)?;
        }
        "app.set-theme" => {
            ensure!(fields.len() == 1, "app.set-theme requires only theme");
            theme()?;
        }
        "app.search" => {
            ensure!(fields.len() == 1, "app.search requires only query");
            required("query", 8192)?;
        }
        "app.library-select" => {
            ensure!(fields.len() == 2, "app.library-select requires kind and id");
            required("id", 256)?;
            required("kind", 32)?;
        }
        "mind.home"
        | "mind.resume-document"
        | "mind.close-document"
        | "mind.next-document"
        | "mind.previous-document"
        | "mind.showcase" => ensure!(fields.is_empty(), "{command} takes no arguments"),
        "mind.exec-apply-file" => {
            ensure!(fields.len() == 2, "file apply requires inputPath and token");
            required("token", 256)?;
            required("inputPath", 8192)?;
            let path =
                std::path::Path::new(args["inputPath"].as_str().context("missing inputPath")?);
            ensure!(
                path.is_absolute()
                    && path
                        .extension()
                        .is_some_and(|e| e.eq_ignore_ascii_case("json"))
                    && path.is_file(),
                "file apply requires an existing absolute JSON workbook path"
            );
        }
        "mind.snapshot-file" => {
            ensure!(
                fields.len() == 2,
                "snapshot-file requires outputPath and token"
            );
            required("token", 256)?;
            required("outputPath", 8192)?;
            let path =
                std::path::Path::new(args["outputPath"].as_str().context("missing outputPath")?);
            ensure!(
                path.is_absolute()
                    && path
                        .extension()
                        .is_some_and(|e| e.eq_ignore_ascii_case("json")),
                "snapshot-file requires an absolute JSON destination"
            );
        }
        "mind.open" | "mind.save" => {
            if command == "mind.open" || !fields.is_empty() {
                ensure!(fields.len() == 1, "{command} requires only a path");
                required("path", 8192)?;
                let path =
                    std::path::Path::new(args["path"].as_str().context("missing workbook path")?);
                ensure!(
                    path.is_absolute()
                        && path
                            .extension()
                            .and_then(|ext| ext.to_str())
                            .is_some_and(|ext| ext.eq_ignore_ascii_case("xmind")
                                || ext.eq_ignore_ascii_case("json")),
                    "{command} requires an absolute workbook filename"
                );
            }
        }
        "mind.new" | "mind.template" | "mind.template-sheet" => {
            if command != "mind.new" || !fields.is_empty() {
                ensure!(fields.len() == 1, "{command} requires only value");
                required("value", 8192)?;
            }
        }
        "mind.snapshot-scene" => {
            ensure!(
                fields.keys().all(|key| matches!(
                    key.as_str(),
                    "scene"
                        | "appearance"
                        | "width"
                        | "height"
                        | "scale"
                        | "sheet"
                        | "select"
                        | "focus"
                        | "zoom"
                        | "minimap"
                        | "actionsJSON"
                        | "workspaceActionsJSON"
                        | "documentActionsJSON"
                        | "benchmarkRender"
                        | "benchmarkLayout"
                )),
                "unknown snapshot argument"
            );
            required("scene", 192)?;
            ensure!(
                matches!(args["appearance"].as_str(), Some("light" | "dark")),
                "invalid map appearance"
            );
            SnapshotSize::from_args(args)?;
            for key in ["sheet", "select", "focus", "zoom", "minimap"] {
                if fields.contains_key(key) {
                    required(key, 8192)?;
                }
            }
            for key in ["actionsJSON", "workspaceActionsJSON", "documentActionsJSON"] {
                if let Some(encoded) = fields.get(key) {
                    let script = encoded
                        .as_str()
                        .context("replay script must be a JSON string")?;
                    ensure!(
                        script.len() <= 2 * 1024 * 1024,
                        "replay script exceeds 2 MiB"
                    );
                    let value: Value = serde_json::from_str(script)?;
                    let steps = value
                        .as_array()
                        .or_else(|| value["steps"].as_array())
                        .or_else(|| value["actions"].as_array())
                        .context("replay script requires an ordered step array")?;
                    ensure!(
                        (1..=4096).contains(&steps.len()),
                        "invalid replay step count"
                    );
                }
            }
            for key in ["benchmarkRender", "benchmarkLayout"] {
                if let Some(samples) = fields.get(key) {
                    ensure!(
                        samples.as_u64().is_some_and(|n| (1..=240).contains(&n)),
                        "invalid benchmark sample count"
                    );
                }
            }
        }
        "app.snapshot-prepare" => {
            ensure!(
                fields.len() == 5,
                "snapshot requires scene, theme, width, height and scale"
            );
            required("scene", 192)?;
            theme()?;
            SnapshotSize::from_args(args)?;
        }
        _ => {}
    }
    Ok(())
}
