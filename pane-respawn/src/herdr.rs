use serde_json::Value;
use std::process::{Command, Stdio};

pub struct Reply {
    pub success: bool,
    pub stdout: String,
    pub stderr: String,
}

impl Reply {
    // herdr writes its error JSON on stderr; stdout is the fallback for a herdr
    // that explains itself there.
    pub fn detail(&self) -> String {
        let text = if self.stderr.trim().is_empty() {
            &self.stdout
        } else {
            &self.stderr
        };
        text.trim().to_string()
    }
}

// argv only, both streams captured: the plugin's own stdout stays empty and a
// failed call's error text can be read back.
pub fn call(bin: &str, args: &[&str]) -> Result<Reply, String> {
    let out = Command::new(bin)
        .args(args)
        .stdin(Stdio::null())
        .output()
        .map_err(|e| format!("cannot run {bin}: {e}"))?;
    Ok(Reply {
        success: out.status.success(),
        stdout: String::from_utf8_lossy(&out.stdout).into_owned(),
        stderr: String::from_utf8_lossy(&out.stderr).into_owned(),
    })
}

// Only the first JSON value is read, so output after the reply does not break parsing.
pub fn first_json(s: &str) -> Option<Value> {
    serde_json::Deserializer::from_str(s)
        .into_iter::<Value>()
        .next()?
        .ok()
}
