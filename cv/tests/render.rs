use std::fs;
use std::process::Command;

#[test]
fn renders_synthetic_cv_without_overwriting_existing_output() {
    let dir = tempfile::tempdir().unwrap();
    let master = dir.path().join("master.yaml");
    let output = dir.path().join("CV.pdf");
    fs::write(&master, include_str!("../master_cv.schema.yaml")).unwrap();
    let build = || {
        Command::new(env!("CARGO_BIN_EXE_cv"))
            .args([
                "build",
                master.to_str().unwrap(),
                "swe",
                "de",
                output.to_str().unwrap(),
            ])
            .output()
            .unwrap()
    };

    let rendered = build();
    assert!(
        rendered.status.success(),
        "{}",
        String::from_utf8_lossy(&rendered.stderr)
    );
    let pdf = fs::read(&output).unwrap();
    assert!(pdf.starts_with(b"%PDF-"));
    assert!(!build().status.success());
    assert_eq!(fs::read(output).unwrap(), pdf);
}

#[test]
fn reduces_optional_content_to_hit_page_limit() {
    let dir = tempfile::tempdir().unwrap();
    let master = dir.path().join("master.yaml");
    let output = dir.path().join("CV.pdf");
    let mut yaml = include_str!("../master_cv.schema.yaml").to_owned();
    for _ in 0..80 {
        yaml.push_str("\n  - title: {en: An optional section}\n    priority: 3\n    prose: {en: Optional content that should be dropped to fit.}\n");
    }
    fs::write(&master, yaml).unwrap();
    let result = Command::new(env!("CARGO_BIN_EXE_cv"))
        .args([
            "build",
            master.to_str().unwrap(),
            "swe",
            "en",
            output.to_str().unwrap(),
        ])
        .output()
        .unwrap();
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert!(String::from_utf8_lossy(&result.stdout).contains("1 page(s), priority ≤ 2"));
}
