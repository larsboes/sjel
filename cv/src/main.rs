use std::collections::BTreeSet;
use std::error::Error;
use std::fs;
use std::io::Write;
use std::path::Path;
use std::process::Command;
use yaml_serde::Value;

type Result<T> = std::result::Result<T, Box<dyn Error>>;

const USAGE: &str = "\
Usage:
  cv profiles MASTER.yaml
  cv build MASTER.yaml PROFILE <en|de> OUTPUT.pdf
  cv build-all MASTER.yaml OUTPUT_DIR [en|de]";

fn collect_tags(value: &Value, tags: &mut BTreeSet<String>) {
    if let Some(map) = value.as_mapping() {
        if let Some(profiles) = value["profiles"].as_sequence() {
            tags.extend(profiles.iter().filter_map(Value::as_str).map(str::to_owned));
        }
        if let Some(priority) = value["priority"].as_mapping() {
            tags.extend(priority.keys().filter_map(Value::as_str).map(str::to_owned));
        }
        for item in map.values() {
            collect_tags(item, tags);
        }
    } else if let Some(list) = value.as_sequence() {
        for item in list {
            collect_tags(item, tags);
        }
    }
}

fn profiles(master: &Value) -> Result<BTreeSet<String>> {
    let mut tags = BTreeSet::from(["default".to_owned()]);
    for field in ["title", "summary"] {
        let variants = master[field]
            .as_mapping()
            .ok_or(format!("missing {field} variants"))?;
        if variants.get("default").is_none() {
            return Err(format!("{field} needs a default variant").into());
        }
        tags.extend(variants.keys().filter_map(Value::as_str).map(str::to_owned));
    }
    for field in ["experience", "education", "skills", "sections"] {
        collect_tags(&master[field], &mut tags);
    }
    if tags.iter().any(|tag| {
        tag.is_empty()
            || !tag
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    }) {
        return Err(
            "profile names must contain only ASCII letters, digits, hyphens or underscores".into(),
        );
    }
    Ok(tags)
}

fn language(lang: &str) -> Result<&str> {
    match lang {
        "en" | "de" => Ok(lang),
        _ => Err("language must be en or de".into()),
    }
}

fn languages<'a>(master: &'a Value, profile: &str) -> Result<Vec<&'a str>> {
    match master["profile_langs"].get(profile) {
        None => Ok(vec!["en", "de"]),
        Some(value) => value
            .as_sequence()
            .ok_or("profile_langs values must be lists")?
            .iter()
            .map(|v| language(v.as_str().unwrap_or_default()))
            .collect(),
    }
}

fn stage(master: &[u8]) -> Result<tempfile::TempDir> {
    let root = tempfile::tempdir()?;
    fs::write(root.path().join("master.yaml"), master)?;
    fs::write(
        root.path().join("cv.typ"),
        include_bytes!("../templates/cv.typ"),
    )?;
    fs::create_dir(root.path().join("icons"))?;
    macro_rules! icon {
        ($name:literal) => {
            fs::write(
                root.path().join(concat!("icons/", $name, ".svg")),
                include_bytes!(concat!("../templates/icons/", $name, ".svg")),
            )?;
        };
    }
    icon!("brand-github");
    icon!("brand-linkedin");
    icon!("mail");
    icon!("map-pin");
    icon!("phone");
    Ok(root)
}

fn typst(root: &Path, args: &[&str], profile: &str, lang: &str, keep: u8) -> Result<Vec<u8>> {
    let out = Command::new("typst")
        .current_dir(root)
        .args(args)
        .args([
            "--root",
            ".",
            "--input",
            "master=master.yaml",
            "--input",
            &format!("profile={profile}"),
            "--input",
            &format!("lang={lang}"),
            "--input",
            &format!("keep={keep}"),
        ])
        .output()
        .map_err(|err| format!("could not run Typst: {err} (install with brew install typst)"))?;
    if !out.status.success() {
        return Err(String::from_utf8_lossy(&out.stderr)
            .trim()
            .to_owned()
            .into());
    }
    Ok(out.stdout)
}

fn build(root: &Path, master: &Value, profile: &str, lang: &str, out: &Path) -> Result<()> {
    let limit = match master["page_limit"].get(profile) {
        None => 1,
        Some(value) => value
            .as_u64()
            .ok_or("page_limit must be a nonnegative integer")?,
    };
    for keep in (1..=3).rev() {
        let query = typst(
            root,
            &["eval", "query(<pages>).first().value", "--in", "cv.typ"],
            profile,
            lang,
            keep,
        )?;
        let pages: u64 = std::str::from_utf8(&query)?.trim().parse()?;
        if limit != 0 && pages > limit {
            continue;
        }
        let pdf = typst(root, &["compile", "cv.typ", "-"], profile, lang, keep)?;
        let dir = out
            .parent()
            .filter(|path| !path.as_os_str().is_empty())
            .unwrap_or(Path::new("."));
        fs::create_dir_all(dir)?;
        let mut pending = tempfile::NamedTempFile::new_in(dir)?;
        pending.write_all(&pdf)?;
        pending
            .persist_noclobber(out)
            .map_err(|e| format!("cannot write {}: {}", out.display(), e.error))?;
        println!("{} ({pages} page(s), priority ≤ {keep})", out.display());
        return Ok(());
    }
    Err(format!("{profile}/{lang}: priority-1 content exceeds the {limit}-page limit").into())
}

fn run(args: &[String]) -> Result<()> {
    let [verb, path, rest @ ..] = args else {
        return Err(USAGE.into());
    };
    let bytes = fs::read(path)?;
    let master = yaml_serde::from_slice(&bytes)?;
    let tags = profiles(&master)?;
    match (verb.as_str(), rest) {
        ("profiles", []) => {
            for profile in tags {
                println!("{profile}");
            }
        }
        ("build", [profile, lang, out]) => {
            if !tags.contains(profile) {
                return Err(format!(
                    "unknown profile {profile}; run cv profiles to list available profiles"
                )
                .into());
            }
            build(
                stage(&bytes)?.path(),
                &master,
                profile,
                language(lang)?,
                Path::new(out),
            )?;
        }
        ("build-all", [out] | [out, _]) => {
            let filter = rest.get(1).map(|lang| language(lang)).transpose()?;
            let root = stage(&bytes)?;
            let mut failed = false;
            for profile in tags {
                for lang in languages(&master, &profile)? {
                    if filter.is_some_and(|only| only != lang) {
                        continue;
                    }
                    let file = Path::new(out).join(format!("CV_{profile}_{lang}.pdf"));
                    if let Err(err) = build(root.path(), &master, &profile, lang, &file) {
                        eprintln!("cv: {err}");
                        failed = true;
                    }
                }
            }
            if failed {
                return Err("one or more builds failed".into());
            }
        }
        _ => return Err(USAGE.into()),
    }
    Ok(())
}

fn main() -> std::process::ExitCode {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if matches!(
        args.first().map(String::as_str),
        None | Some("--help" | "-h")
    ) {
        println!("{USAGE}");
        return std::process::ExitCode::SUCCESS;
    }
    match run(&args) {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("cv: {err}");
            std::process::ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn discovers_profiles_from_variants_and_nested_items() {
        let mut master: Value =
            yaml_serde::from_str(include_str!("../master_cv.schema.yaml")).unwrap();
        master["experience"][0]["bullets"][0]["profiles"] =
            yaml_serde::from_str("[nested]").unwrap();
        master["experience"][0]["priority"] =
            yaml_serde::from_str("{default: 1, other: 2}").unwrap();
        assert_eq!(
            profiles(&master).unwrap(),
            ["default", "nested", "other", "swe"]
                .map(str::to_owned)
                .into()
        );
    }

    #[test]
    fn batch_honors_profile_languages() {
        let master = yaml_serde::from_str("profile_langs: {swe: [en]}").unwrap();
        assert_eq!(languages(&master, "swe").unwrap(), ["en"]);
        assert_eq!(languages(&master, "default").unwrap(), ["en", "de"]);
    }

    #[test]
    fn rejects_profile_names_that_can_escape_output_directory() {
        let master = yaml_serde::from_str(
            "title: {default: A, '../../elsewhere': B}\nsummary: {default: C}",
        )
        .unwrap();
        assert!(profiles(&master).is_err());
    }
}
