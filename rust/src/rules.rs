use serde_json::{json, Value};
use std::{collections::BTreeSet, fs, io, path::Path};

pub const START: &str = "doubleclick.net
googlesyndication.com
googleadservices.com
amazon-adsystem.com
adsrvr.org
adnxs.com
ads.pubmatic.com
scorecardresearch.com
";

pub fn parse(input: &str) -> Result<BTreeSet<String>, String> {
    let mut hosts = BTreeSet::new();
    for (n, line) in input.lines().enumerate() {
        let name = line.trim().to_ascii_lowercase();
        if name.is_empty() || name.starts_with('#') {
            continue;
        }
        if name.len() > 253
            || !name.contains('.')
            || name.split('.').any(|part| {
                part.is_empty()
                    || part.len() > 63
                    || part.starts_with('-')
                    || part.ends_with('-')
                    || !part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
            })
        {
            return Err(format!(
                "Line {}: expected a hostname or IPv4 address",
                n + 1
            ));
        }
        hosts.insert(name);
    }
    Ok(hosts)
}
#[cfg(test)]
fn matches(host: &str, rule: &str) -> bool {
    let host = host.trim().to_ascii_lowercase();
    host == rule
        || host
            .strip_suffix(rule)
            .is_some_and(|prefix| prefix.ends_with('.'))
}

pub fn compile(hosts: &BTreeSet<String>, allow: &BTreeSet<String>) -> Vec<Value> {
    let mut result = vec![];
    for (set, action, priority) in [(hosts, "block", 1), (allow, "allow", 2)] {
        for chunk in set.iter().collect::<Vec<_>>().chunks(500) {
            result.push(
                json!({"id":result.len()+1,"priority":priority,"action":{"type":action},
            "condition":{"requestDomains":chunk,"excludedResourceTypes":["main_frame"]}}),
            );
        }
    }
    result
}

pub fn export(root: &Path, compiled: &[Value], token: &str, paused: bool) -> io::Result<()> {
    let rules = serde_json::to_vec(compiled)?;
    for browser in ["Brave", "Firefox"] {
        let dir = root.join(browser);
        fs::create_dir_all(&dir)?;
        let mut manifest = json!({
        "manifest_version":3,"name":"StreamGuard","version":"2.1.0",
        "permissions":["declarativeNetRequest","declarativeNetRequestFeedback","storage","alarms"],
        "host_permissions":["http://127.0.0.1/*"],
        "background":{"service_worker":"worker.js"},
        "action":{"default_popup":"popup.html"},
        "declarative_net_request":{"rule_resources":[{"id":"ads","enabled":!paused,"path":"rules.json"}]}
        });
        if browser == "Firefox" {
            manifest["background"] = json!({"scripts":["worker.js"]});
            manifest["browser_specific_settings"] = json!({"gecko":{"id":"streamguard@streamguard.local","data_collection_permissions":{"required":["none"]}}});
        }
        let worker = format!(
            "const token={:?}, client={:?};\n{}",
            token,
            browser,
            include_str!("../worker.js")
        );
        for (name, data) in [
            ("worker.js", worker.as_bytes()),
            ("rules.json", rules.as_slice()),
            ("popup.js", include_bytes!("../popup.js").as_slice()),
            ("popup.html", include_bytes!("../popup.html").as_slice()),
            (
                "manifest.json",
                serde_json::to_vec_pretty(&manifest)?.as_slice(),
            ),
        ] {
            let tmp = dir.join(format!("{name}.tmp"));
            fs::write(&tmp, data)?;
            fs::rename(tmp, dir.join(name))?;
        }
    }
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn export_and_replace() {
        let dir = std::env::temp_dir().join(format!("sg-test-{}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        export(
            &dir,
            &compile(&parse(START).unwrap(), &BTreeSet::new()),
            "test",
            false,
        )
        .unwrap();
        export(
            &dir,
            &compile(&parse("ads.example.org").unwrap(), &BTreeSet::new()),
            "test",
            false,
        )
        .unwrap();
        for browser in ["Brave", "Firefox"] {
            let folder = dir.join(browser);
            let read = |name: &str| -> Value {
                serde_json::from_slice(&fs::read(folder.join(name)).unwrap()).unwrap()
            };
            let manifest = read("manifest.json");
            let path = manifest["declarative_net_request"]["rule_resources"][0]["path"]
                .as_str()
                .unwrap();
            let list = read(path);
            assert_eq!(list.as_array().unwrap().len(), 1);
            assert_eq!(list[0]["condition"]["requestDomains"][0], "ads.example.org");
            assert!(folder.join("popup.html").is_file() && folder.join("popup.js").is_file());
        }
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn boundary() {
        assert!(matches("AD.doubleclick.net", "doubleclick.net"));
        assert!(!matches("notdoubleclick.net", "doubleclick.net"));
    }
    #[test]
    fn clean() {
        assert_eq!(parse("A.org\na.org\n# comment").unwrap().len(), 1);
        for bad in ["https://example.org", "*.org", "a..com", "com"] {
            assert!(parse(bad).is_err())
        }
    }
    #[test]
    fn removed() {
        let mut h = parse(START).unwrap();
        h.remove("doubleclick.net");
        let rules = compile(&h, &BTreeSet::new());
        assert_eq!(
            rules[0]["condition"]["requestDomains"]
                .as_array()
                .unwrap()
                .len(),
            7
        );
        assert!(!json!(rules).to_string().contains("doubleclick"));
        assert_eq!(
            rules[0]["condition"]["excludedResourceTypes"][0],
            "main_frame"
        );
    }
}
