use serde_json::Value;
use std::fs;
use std::io::ErrorKind;

pub const DEFAULT_RESUME: &str = "claude --resume {id}";

// The `resume` template from <config dir>/config.json. A missing file or a missing
// top-level `resume` is the default; a file that is there but unusable is an error,
// because the string is typed into a shell.
pub fn resume_template(config_dir: Option<&str>) -> Result<String, String> {
    let Some(dir) = config_dir else {
        return Ok(DEFAULT_RESUME.to_string());
    };
    let path = format!("{dir}/config.json");
    let text = match fs::read_to_string(&path) {
        Ok(t) => t,
        Err(e) if e.kind() == ErrorKind::NotFound && fs::symlink_metadata(&path).is_err() => {
            return Ok(DEFAULT_RESUME.to_string());
        }
        Err(e) => return Err(format!("cannot read {path}: {e}")),
    };
    let value: Value =
        serde_json::from_str(&text).map_err(|e| format!("{path} is not valid JSON: {e}"))?;
    if !value.is_object() {
        return Err(format!("{path} is not a JSON object"));
    }
    let Some(resume) = value.get("resume") else {
        return Ok(DEFAULT_RESUME.to_string());
    };
    let Some(template) = resume.as_str() else {
        return Err(format!("{path}: \"resume\" is not a string"));
    };
    if template.chars().any(char::is_control) {
        return Err(format!("{path}: \"resume\" has a control character"));
    }
    if !template.contains("{id}") {
        return Err(format!("{path}: \"resume\" has no {{id}}"));
    }
    Ok(template.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testutil::unique_dir;

    fn load(dir: &std::path::Path, body: Option<&str>) -> Result<String, String> {
        if let Some(b) = body {
            fs::write(dir.join("config.json"), b).unwrap();
        }
        resume_template(Some(dir.to_str().unwrap()))
    }

    #[test]
    fn a_missing_dir_a_missing_file_and_a_config_without_resume_are_the_default() {
        let dir = unique_dir("cfg-default");
        assert_eq!(load(&dir, None).unwrap(), DEFAULT_RESUME);
        assert_eq!(resume_template(None).unwrap(), DEFAULT_RESUME);
        let gone = dir.join("no-such-dir");
        assert_eq!(
            resume_template(Some(gone.to_str().unwrap())).unwrap(),
            DEFAULT_RESUME
        );
        assert_eq!(
            load(&dir, Some(r#"{"projects": "~/x"}"#)).unwrap(),
            DEFAULT_RESUME
        );
        assert_eq!(
            load(&dir, Some(r#"{"other": {"resume": "evil {id}"}}"#)).unwrap(),
            DEFAULT_RESUME,
            "a resume key inside a nested object is not read"
        );

        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn a_resume_string_is_returned_with_its_escapes_decoded() {
        let dir = unique_dir("cfg-ok");
        assert_eq!(
            load(&dir, Some(r#"{"resume": "my-resume {id}"}"#)).unwrap(),
            "my-resume {id}"
        );
        assert_eq!(
            load(
                &dir,
                Some(r#"{"resume": "claude --resume {id} --model \"opus\" --x a\\b"}"#)
            )
            .unwrap(),
            r#"claude --resume {id} --model "opus" --x a\b"#
        );
        assert_eq!(
            load(&dir, Some(r#"{"resume": "a {id} and {id}"}"#)).unwrap(),
            "a {id} and {id}",
            "{{id}} is replaced later, every occurrence"
        );
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn every_way_a_resume_can_be_wrong_is_an_error_naming_the_problem() {
        let dir = unique_dir("cfg-bad");
        let cases: &[(&str, &str)] = &[
            ("{nope", "not valid JSON"),
            (
                r#"{"resume": "claude --model "opus" {id}"}"#,
                "not valid JSON",
            ),
            (r#"{"resume": 5}"#, "not a string"),
            ("[]", "not a JSON object"),
            (r#""claude --resume {id}""#, "not a JSON object"),
            (r#"{"resume": null}"#, "not a string"),
            (r#"{"resume": "claude --continue"}"#, "{id}"),
            (r#"{"resume": ""}"#, "{id}"),
            // \n in the file is the two characters backslash-n, decoded by JSON to a line break.
            (
                r#"{"resume": "claude {id}\nrm -rf x"}"#,
                "control character",
            ),
            (r#"{"resume": "claude {id}\u0009x"}"#, "control character"),
            // A raw line break or tab inside a JSON string is invalid JSON.
            ("{\"resume\": \"claude {id}\nrm -rf x\"}", "not valid JSON"),
            ("{\"resume\": \"claude\t{id}\"}", "not valid JSON"),
        ];
        for (body, want) in cases {
            let err = load(&dir, Some(body)).unwrap_err();
            assert!(err.contains(want), "{body:?}: {err}");
        }
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn a_config_that_cannot_be_read_is_an_error_not_the_default() {
        let dir = unique_dir("cfg-unreadable");
        fs::create_dir(dir.join("config.json")).unwrap();
        let err = load(&dir, None).unwrap_err();
        assert!(err.contains("cannot read"), "{err}");
        let _ = fs::remove_dir_all(dir);

        let dir = unique_dir("cfg-dangling");
        std::os::unix::fs::symlink(dir.join("gone.json"), dir.join("config.json")).unwrap();
        let err = load(&dir, None).unwrap_err();
        assert!(err.contains("cannot read"), "{err}");
        let _ = fs::remove_dir_all(dir);
    }
}
