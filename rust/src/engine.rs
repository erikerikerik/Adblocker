use crate::rules;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    fs,
    hash::{DefaultHasher, Hash, Hasher},
    path::Path,
    time::Instant,
};

#[derive(Clone, Serialize, Deserialize)]
pub struct List {
    pub url: String,
    pub enabled: bool,
    pub hosts: BTreeSet<String>,
}
pub fn now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}
#[derive(Clone, Serialize, Deserialize, Hash)]
pub struct Timer {
    pub host: String,
    pub allow: bool,
    pub until: u64,
}
#[derive(Clone, Serialize, Deserialize)]
pub struct Config {
    #[serde(default)]
    pub timers: Vec<Timer>,
    pub block: String,
    pub allow: String,
    pub lists: Vec<List>,
    pub paused: bool,
    pub upstream: String,
}
impl Config {
    pub fn load(root: &Path) -> std::io::Result<Self> {
        let path = root.join("config.json");
        if path.exists() {
            return Ok(serde_json::from_slice(&fs::read(path)?)?);
        }
        let legacy = root.join("hosts.txt");
        Ok(Self{timers:vec![],block:if legacy.exists(){fs::read_to_string(legacy)?}else{rules::START.into()},
 allow:"openai.com\nchatgpt.com\noaistatic.com\noaiusercontent.com\nopenaiusercontent.com\nopenaiapi-site.azureedge.net\nai.com".into(),paused:false,upstream:"1.1.1.1".into(),
 lists:["https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts","https://big.oisd.nl/domainswild","https://raw.githubusercontent.com/hagezi/dns-blocklists/main/domains/pro.txt"].map(|url|List{url:url.into(),enabled:false,hosts:BTreeSet::new()}).into()})
    }
    pub fn policy(&self) -> Result<Policy, String> {
        let mut hosts = rules::parse(&self.block)?;
        for list in &self.lists {
            if list.enabled {
                hosts.extend(list.hosts.iter().cloned())
            }
        }
        let allow = rules::parse(&self.allow)?;
        if hosts
            .iter()
            .chain(&allow)
            .map(|h| h.len() + 4)
            .sum::<usize>()
            > 7_000_000
        {
            return Err("Combined rules exceed browser storage budget (7 MB)".into());
        }
        let mut compiled = rules::compile(&hosts, &allow);
        let permanent = compiled.len();
        let mut expires = BTreeMap::new();
        let mut timers = vec![];
        let time = now();
        for t in self.timers.iter().filter(|t| t.until > time) {
            if timers.len() >= 100 {
                return Err("Limit: 100 temporary rules".into());
            }
            let id = compiled.len() + 1;
            expires.insert(id, t.until);
            timers.push(t.clone());
            let action = if t.allow { "allow" } else { "block" };
            let priority = if t.allow { 2 } else { 1 };
            compiled.push(
                serde_json::json!({"id":id,"priority":priority,"action":{"type":action},
                "condition":{"requestDomains":[t.host],"excludedResourceTypes":["main_frame"]}}),
            );
        }
        let mut hash = DefaultHasher::new();
        compiled.hash(&mut hash);
        timers.hash(&mut hash);
        let upstream = self
            .upstream
            .parse::<std::net::Ipv4Addr>()
            .map_err(|_| "Expected an IPv4 DNS server")?;
        if upstream.is_loopback() || upstream.is_unspecified() {
            return Err("Choose a non-local upstream".into());
        }
        Ok(Policy {
            permanent,
            expires,
            timers,
            hosts,
            allow,
            compiled,
            revision: hash.finish().to_string(),
            paused: self.paused,
            upstream,
        })
    }
    pub fn save(&self, root: &Path) -> std::io::Result<()> {
        let tmp = root.join("config.tmp");
        fs::write(&tmp, serde_json::to_vec(self)?)?;
        fs::rename(tmp, root.join("config.json"))
    }
}
pub struct Policy {
    pub permanent: usize,
    pub expires: BTreeMap<usize, u64>,
    pub timers: Vec<Timer>,
    pub hosts: BTreeSet<String>,
    pub allow: BTreeSet<String>,
    pub compiled: Vec<Value>,
    pub revision: String,
    pub paused: bool,
    pub upstream: std::net::Ipv4Addr,
}
impl Policy {
    pub fn blocked(&self, host: &str) -> bool {
        let mut name = host;
        let mut block = false;
        let time = now();
        for timer in &self.timers {
            if time < timer.until
                && (host == timer.host
                    || host
                        .strip_suffix(&timer.host)
                        .is_some_and(|s| s.ends_with('.')))
            {
                if timer.allow {
                    return false;
                }
                block = true;
            }
        }
        loop {
            if self.allow.contains(name) {
                return false;
            }
            block |= self.hosts.contains(name);
            match name.split_once('.') {
                Some((_, rest)) => name = rest,
                None => return block,
            }
        }
    }
}
pub struct Engine {
    pub policy: Policy,
    pub feed: VecDeque<(Instant, String, String, String)>,
    pub clients: BTreeMap<String, (Instant, String, bool)>,
    pub blocked: u64,
    pub dns: u64,
    pub dns_block: u64,
    pub top: BTreeMap<String, u64>,
}
impl Engine {
    pub fn new(policy: Policy) -> Self {
        Self {
            policy,
            feed: Default::default(),
            clients: Default::default(),
            blocked: 0,
            dns: 0,
            dns_block: 0,
            top: Default::default(),
        }
    }
    pub fn record(&mut self, source: &str, host: &str, result: &str) {
        if source == "DNS" {
            self.dns += 1;
            if result == "Blocked" {
                self.dns_block += 1
            }
        }
        if result == "Blocked" || result == "Block match" {
            self.blocked += 1;
            if self.top.len() < 5000 || self.top.contains_key(host) {
                *self.top.entry(host.into()).or_default() += 1;
            }
        }
        self.feed
            .push_front((Instant::now(), source.into(), host.into(), result.into()));
        self.feed.truncate(1000);
    }
}
pub fn download(url: &str) -> Result<BTreeSet<String>, String> {
    let out = std::process::Command::new("/usr/bin/curl")
        .args([
            "-q",
            "-fsSL",
            "--proto",
            "=https",
            "--max-filesize",
            "15000000",
            "--max-time",
            "35",
            "--",
            url,
        ])
        .output()
        .map_err(|e| e.to_string())?;
    if !out.status.success() {
        return Err("HTTPS download failed".into());
    }
    let mut hosts = BTreeSet::new();
    for line in String::from_utf8_lossy(&out.stdout).lines() {
        let mut fields = line.split('#').next().unwrap().split_whitespace();
        let name = match fields.next() {
            Some("0.0.0.0" | "127.0.0.1" | "::" | "::1") => fields.next().unwrap_or(""),
            Some(s) => s,
            None => continue,
        };
        let name = name.trim_start_matches("*.");
        if let Ok(set) = rules::parse(name) {
            hosts.extend(set)
        }
    }
    if hosts.is_empty() {
        Err("No usable hosts found".into())
    } else {
        Ok(hosts)
    }
}
#[test]
fn precedence() {
    let mut cfg = Config {
        timers: vec![],
        block: "example.org".into(),
        allow: "safe.example.org".into(),
        lists: vec![],
        paused: false,
        upstream: "1.1.1.1".into(),
    };
    let p = cfg.policy().unwrap();
    assert!(p.blocked("ads.example.org"));
    assert!(!p.blocked("x.safe.example.org"));
    assert!(!p.blocked("notexample.org"));
    cfg.block.clear();
    assert!(!cfg.policy().unwrap().blocked("ads.example.org"));
    cfg.timers.push(Timer {
        host: "example.org".into(),
        until: now() + 300,
        allow: false,
    });
    let mut policy = cfg.policy().unwrap();
    assert!(policy.blocked("ads.example.org"));
    assert!(!policy.blocked("safe.example.org"));
    assert_eq!(policy.compiled.len(), policy.permanent + 1);
    policy.timers[0].until = 0;
    assert!(!policy.blocked("ads.example.org"));
    cfg.timers[0].until = 0;
    assert!(cfg.policy().unwrap().expires.is_empty());
}
