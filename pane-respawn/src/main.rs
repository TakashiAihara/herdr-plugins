#[cfg(test)]
mod testutil {
    // A fresh directory made with `create_dir`, which fails if the name exists, so a test never
    // writes into a directory somebody else prepared at a predictable path.
    pub fn unique_dir(name: &str) -> std::path::PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.subsec_nanos());
        for n in 0..1000u32 {
            // Under the target directory (CARGO_TARGET_DIR when set; removed by `cargo clean`), not
            // the system temp directory: a failed assertion skips any cleanup, and /tmp is often a
            // small tmpfs.
            let target = std::env::var_os("CARGO_TARGET_DIR").map_or_else(
                || std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("target"),
                std::path::PathBuf::from,
            );
            let base = target.join("test-tmp");
            std::fs::create_dir_all(&base)
                .unwrap_or_else(|e| panic!("cannot create {base:?}: {e}"));
            let dir = base.join(format!(
                "pane-respawn-{name}-{}-{nanos}-{n}",
                std::process::id()
            ));
            match std::fs::create_dir(&dir) {
                Ok(()) => return dir,
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
                Err(e) => panic!("cannot create a test directory: {e}"),
            }
        }
        panic!("no free test directory name for {name}");
    }
}

mod config;
mod herdr;

use serde_json::Value;

type Res<T> = Result<T, String>;

// An empty variable counts as unset.
fn var(k: &str) -> Option<String> {
    std::env::var(k).ok().filter(|v| !v.is_empty())
}

fn warn(msg: &str) {
    eprintln!("pane-respawn: warning: {msg}");
}

// A pane id goes to herdr as an argument; a leading '-' would read as a flag.
fn valid_pane_id(id: &str) -> bool {
    let mut chars = id.chars();
    if !chars
        .next()
        .is_some_and(|c| c.is_ascii_alphanumeric() || c == '_')
    {
        return false;
    }
    chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | ':' | '-'))
}

// The session id is typed into a shell after --resume; a leading '-' would read as
// a flag to claude, and anything outside this set is shell syntax.
fn valid_session_id(id: &str) -> bool {
    let mut chars = id.chars();
    if !chars.next().is_some_and(|c| c.is_ascii_alphanumeric()) {
        return false;
    }
    chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
}

// Only the pane's own fields are read; `tokens` holds user values.
fn working_dir(pane: &Value) -> Option<&str> {
    ["foreground_cwd", "cwd"]
        .iter()
        .filter_map(|k| pane.get(*k).and_then(Value::as_str))
        .find(|s| !s.is_empty())
}

struct PaneInfo {
    session: String,
    dir: String,
}

fn pane_info(stdout: &str, pane: &str) -> Res<PaneInfo> {
    let v = herdr::first_json(stdout)
        .ok_or_else(|| format!("pane get {pane} returned no JSON: {}", stdout.trim()))?;
    let p = v
        .get("result")
        .and_then(|r| r.get("pane"))
        .ok_or_else(|| format!("pane get {pane} returned no pane: {}", stdout.trim()))?;
    let is_claude = |v: &Value| v.get("agent").and_then(Value::as_str) == Some("claude");
    let session = p.get("agent_session");
    let claude_session = session
        .is_some_and(|s| is_claude(s) && s.get("kind").and_then(Value::as_str) == Some("id"));
    if !is_claude(p) || !claude_session {
        return Err(format!("pane {pane} has no Claude Code session"));
    }
    let id = session
        .and_then(|s| s.get("value"))
        .and_then(Value::as_str)
        .filter(|id| valid_session_id(id))
        .ok_or_else(|| format!("pane {pane} has no usable session id"))?;
    let dir = working_dir(p).ok_or_else(|| format!("pane {pane} has no working directory"))?;
    Ok(PaneInfo {
        session: id.to_string(),
        dir: dir.to_string(),
    })
}

fn split_pane_id(stdout: &str, pane: &str) -> Res<String> {
    herdr::first_json(stdout)
        .and_then(|v| {
            v.pointer("/result/pane/pane_id")
                .and_then(Value::as_str)
                .map(str::to_string)
        })
        .filter(|id| valid_pane_id(id) && id.as_str() != pane)
        .ok_or_else(|| {
            format!(
                "split of {pane} did not return a new pane id: {}",
                stdout.trim()
            )
        })
}

// Only a failed `pane get` whose error JSON says pane_not_found proves the pane is
// gone; a success or any other failure means it may still be running.
fn reports_pane_not_found(stderr: &str) -> bool {
    let Some(v) = herdr::first_json(stderr) else {
        return false;
    };
    v.pointer("/error/code").and_then(Value::as_str) == Some("pane_not_found")
}

fn pane_gone(bin: &str, pane: &str) -> bool {
    match herdr::call(bin, &["pane", "get", pane]) {
        Ok(r) if !r.success => reports_pane_not_found(&r.stderr),
        _ => false,
    }
}

// One herdr call whose reply is not needed: a failure to start herdr and a non-zero exit
// are both an Err with the reason.
fn step(bin: &str, args: &[&str]) -> Res<()> {
    let r = herdr::call(bin, args)?;
    if r.success {
        Ok(())
    } else {
        Err(r.detail())
    }
}

// A second press while a respawn of the same pane is still running would split the
// same pane again and could resume the session twice, so one run per pane holds a
// lock file made with create_new (fails if it exists). A lock older than a minute was
// left by a run that was killed and is taken over.
struct Lock(std::path::PathBuf);

impl Drop for Lock {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

fn lock_pane(pane: &str) -> Res<Lock> {
    let dir = var("HERDR_PLUGIN_STATE_DIR").unwrap_or_else(|| {
        let home = std::env::var("HOME").unwrap_or_default();
        let base = var("XDG_STATE_HOME").unwrap_or_else(|| format!("{home}/.local/state"));
        format!("{base}/herdr-pane-respawn")
    });
    std::fs::create_dir_all(&dir).map_err(|e| format!("cannot create {dir}: {e}"))?;
    let path = std::path::Path::new(&dir).join(format!("{}.lock", pane.replace(':', "_")));
    for _ in 0..2 {
        match std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&path)
        {
            Ok(_) => return Ok(Lock(path)),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                let stale = std::fs::metadata(&path)
                    .and_then(|m| m.modified())
                    .ok()
                    .and_then(|t| t.elapsed().ok())
                    .is_some_and(|age| age.as_secs() > 60);
                if !stale {
                    return Err(format!("a respawn of {pane} is already running ({path:?})"));
                }
                let _ = std::fs::remove_file(&path);
            }
            Err(e) => return Err(format!("cannot create {path:?}: {e}")),
        }
    }
    Err(format!("could not take the lock {path:?}"))
}

fn run() -> Res<()> {
    let pane = var("HERDR_PANE_ID").unwrap_or_default();
    if !valid_pane_id(&pane) {
        return Err(format!("HERDR_PANE_ID is empty or not a pane id: '{pane}'"));
    }
    let template = config::resume_template(var("HERDR_PLUGIN_CONFIG_DIR").as_deref())?;
    let _lock = lock_pane(&pane)?;
    let bin = var("HERDR_BIN_PATH").unwrap_or_else(|| "herdr".to_string());

    let got = herdr::call(&bin, &["pane", "get", &pane])?;
    if !got.success {
        return Err(format!("pane get {pane} failed: {}", got.detail()));
    }
    let info = pane_info(&got.stdout, &pane)?;

    let split = herdr::call(
        &bin,
        &[
            "pane",
            "split",
            &pane,
            "--direction",
            "right",
            "--cwd",
            &info.dir,
        ],
    )?;
    if !split.success {
        return Err(format!("could not split {pane}: {}", split.detail()));
    }
    let new = split_pane_id(&split.stdout, &pane)?;

    // The focus moves while the old pane is still there: right after the split the
    // new pane is its right neighbour, and closing the focused pane first would send
    // the focus somewhere else.
    match herdr::call(
        &bin,
        &["pane", "focus", "--pane", &pane, "--direction", "right"],
    ) {
        Err(e) => warn(&format!("could not move the focus onto {new}: {e}")),
        Ok(focus) if !focus.success => warn(&format!(
            "could not move the focus onto {new}: {}",
            focus.detail()
        )),
        Ok(focus) => {
            let landed = herdr::first_json(&focus.stdout).and_then(|v| {
                v.pointer("/result/focus/focused_pane_id")
                    .and_then(Value::as_str)
                    .map(str::to_string)
            });
            if landed.as_deref() != Some(new.as_str()) {
                warn(&format!(
                    "the focus did not land on {new}: {}",
                    focus.detail()
                ));
            }
        }
    }

    // A failed close is checked against the pane itself: if it is still there its
    // claude may still run, and the same session must never run in two panes, so the
    // focus goes back, the new pane is closed again and nothing is resumed.
    // A herdr that cannot even be started counts as a failed step here, so the rollback
    // still runs to the end.
    if let Err(close_err) = step(&bin, &["pane", "close", &pane]) {
        if pane_gone(&bin, &pane) {
            warn(&format!(
                "closing {pane} reported an error, but the pane is gone: {close_err}"
            ));
        } else {
            let mut problems = vec![format!("could not close {pane}: {close_err}")];
            if let Err(e) = step(
                &bin,
                &["pane", "focus", "--pane", &new, "--direction", "left"],
            ) {
                problems.push(format!("could not move the focus back to {pane}: {e}"));
            }
            if let Err(e) = step(&bin, &["pane", "close", &new]) {
                problems.push(format!("could not close the new pane {new} either: {e}"));
            }
            return Err(problems.join("\npane-respawn: "));
        }
    }

    let cmd = template.replace("{id}", &info.session);
    let sent = herdr::call(&bin, &["pane", "run", &new, &cmd])?;
    if !sent.success {
        let mut msg = format!(
            "could not type the resume command into {new}, a plain shell; run it there: {cmd}"
        );
        let detail = sent.detail();
        if !detail.is_empty() {
            msg.push_str(&format!(" ({detail})"));
        }
        return Err(msg);
    }
    Ok(())
}

fn main() {
    // fetch-or-build.sh runs the installed binary with `probe` to see that it starts.
    // Only a bare run acts: an argument typed by hand (--help, a typo) inside a Claude pane
    // must not respawn that pane.
    let args: Vec<String> = std::env::args().skip(1).collect();
    let result = match args
        .iter()
        .map(String::as_str)
        .collect::<Vec<_>>()
        .as_slice()
    {
        [] => run(),
        ["probe"] => {
            println!("ok");
            Ok(())
        }
        _ => Err(
            "usage: pane-respawn (run with no arguments from a Herdr plugin action)".to_string(),
        ),
    };
    if let Err(msg) = result {
        eprintln!("pane-respawn: {msg}");
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pane_ids_start_with_a_letter_digit_or_underscore() {
        for ok in ["w1:p2", "_p:1-x", "a", "0:1", "P_9"] {
            assert!(valid_pane_id(ok), "{ok}");
        }
        for bad in ["", "-x", ":x", "w 1", "w;1", "w\n1", "é:1", "w/p"] {
            assert!(!valid_pane_id(bad), "{bad:?}");
        }
    }

    #[test]
    fn session_ids_are_typed_into_a_shell_so_their_set_is_smaller() {
        for ok in [
            "abc-123",
            "7fd9be5c-b566-4ad3-a63e-b160f2f8b66e",
            "a.b_c-d",
            "A9",
            "x",
        ] {
            assert!(valid_session_id(ok), "{ok}");
        }
        for bad in [
            "", "-abc", "_abc", "a:b", "a;b", "a b", "a'b", "a.b/c", "é", "a$b",
        ] {
            assert!(!valid_session_id(bad), "{bad:?}");
        }
    }

    #[test]
    fn the_directory_is_foreground_cwd_then_cwd_and_never_tokens() {
        let pane = serde_json::json!({
            "agent": "claude",
            "cwd": "/home/u",
            "foreground_cwd": "/work/claude",
            "tokens": {"cwd": "/elsewhere", "foreground_cwd": "/elsewhere"}
        });
        assert_eq!(working_dir(&pane), Some("/work/claude"));
        let pane = serde_json::json!({"foreground_cwd": "", "cwd": "/home/u"});
        assert_eq!(working_dir(&pane), Some("/home/u"));
        let pane = serde_json::json!({"cwd": "/home/u"});
        assert_eq!(working_dir(&pane), Some("/home/u"));
        let pane = serde_json::json!({"foreground_cwd": 5, "cwd": "/home/u"});
        assert_eq!(working_dir(&pane), Some("/home/u"));
        let pane = serde_json::json!({"cwd": ""});
        assert_eq!(working_dir(&pane), None);
        let pane = serde_json::json!({"tokens": {"cwd": "/x"}});
        assert_eq!(working_dir(&pane), None);
    }

    #[test]
    fn only_a_pane_not_found_error_json_proves_the_pane_is_gone() {
        assert!(reports_pane_not_found(
            r#"{"error":{"code":"pane_not_found","message":"pane w1:p2 not found"},"id":"cli:pane:get"}"#
        ));
        assert!(reports_pane_not_found(
            "{\"error\":{\"code\":\"pane_not_found\"}}\nnoise after"
        ));
        for not_gone in [
            r#"{"error":{"code":"server_busy"}}"#,
            r#"{"error":{"code":"timeout"}}"#,
            r#"{"result":{"pane":{}}}"#,
            "not json",
            "",
        ] {
            assert!(!reports_pane_not_found(not_gone), "{not_gone}");
        }
    }
}
