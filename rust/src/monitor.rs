use crate::{
    engine::{now, Config, Timer},
    rules,
};
use eframe::egui::{self as eg, Ui};
use std::{
    collections::{BTreeMap, VecDeque},
    net::SocketAddr,
    process::Command,
    sync::mpsc,
    time::{Duration, Instant},
};

#[derive(Clone, Debug, Default, PartialEq, Eq, PartialOrd, Ord)]
struct Socket {
    name: String,
    pid: u32,
    protocol: String,
    local: String,
    peer: Option<SocketAddr>,
    state: String,
}
fn parse(data: &str) -> Vec<Socket> {
    let mut rows = Vec::new();
    let mut process = Socket::default();
    let mut socket = None::<Socket>;
    for line in data.lines().chain(["p"]) {
        let Some((key, value)) = line.split_at_checked(1) else {
            continue;
        };
        if matches!(key, "p" | "f") {
            if let Some(s) = socket.take() {
                if !s.local.is_empty() && matches!(s.protocol.as_str(), "TCP" | "UDP") {
                    rows.push(s)
                }
            }
        }
        match key {
            "p" => {
                process = Socket {
                    pid: value.parse().unwrap_or_default(),
                    ..Default::default()
                }
            }
            "c" => process.name = value.into(),
            "f" => socket = Some(process.clone()),
            _ => {
                if let Some(s) = socket.as_mut() {
                    match key {
                        "P" => s.protocol = value.into(),
                        "T" => {
                            if let Some(state) = value.strip_prefix("ST=") {
                                s.state = state.into()
                            }
                        }
                        "n" => {
                            let (local, peer) = value.split_once("->").unwrap_or((value, ""));
                            s.local = local.into();
                            s.peer = peer.parse().ok();
                        }
                        _ => {}
                    }
                }
            }
        }
    }
    rows.sort();
    rows.dedup();
    rows
}
type Scan = Result<Vec<Socket>, String>;
fn scan() -> Scan {
    let output = Command::new("/usr/sbin/lsof")
        .args(["-nP", "-iTCP", "-iUDP", "-FpcfPnT"])
        .output()
        .map_err(|e| e.to_string())?;
    let rows = parse(&String::from_utf8_lossy(&output.stdout));
    if !output.status.success() && rows.is_empty() {
        return Err("Cannot read sockets for this account".into());
    }
    Ok(rows)
}
#[derive(Default)]
pub struct Monitor {
    jump: bool,
    pending: Option<mpsc::Receiver<Scan>>,
    last: Option<Instant>,
    error: String,
    rows: Vec<Socket>,
    history: VecDeque<(Instant, Socket)>,
    selected: Option<Socket>,
    search: String,
    freeze: bool,
    listeners: bool,
    past: bool,
    protocol: usize,
    recording: bool,
    ad: bool,
    samples: BTreeMap<String, [usize; 2]>,
    counts: [usize; 2],
    discovery: bool,
    pub draft: String,
    pub lifetime: u64,
    pub permit: bool,
}
impl Monitor {
    pub fn recording(&self) -> bool {
        self.recording && !self.freeze
    }
    pub fn take_draft(&mut self) -> bool {
        std::mem::take(&mut self.jump)
    }
    pub fn tick(&mut self, visible: bool) {
        if let Some(rx) = &self.pending {
            let result = match rx.try_recv() {
                Ok(result) => result,
                Err(mpsc::TryRecvError::Empty) => return,
                Err(_) => Err("Scan interrupted".into()),
            };
            self.pending = None;
            self.last = Some(Instant::now());
            match result {
                Err(err) => self.error = err,
                Ok(rows) => {
                    self.error.clear();
                    let time = Instant::now();
                    for s in &rows {
                        if self.rows.binary_search(s).is_err() {
                            self.history.push_front((time, s.clone()));
                        }
                    }
                    self.history.truncate(2000);
                    if self.recording {
                        let index = self.ad as usize;
                        self.counts[index] += 1;
                        let mut seen = std::collections::BTreeSet::new();
                        for s in &rows {
                            if let Some(addr) = s.peer {
                                if !addr.ip().is_loopback() {
                                    seen.insert(format!("{}   {}", s.name, addr.ip()));
                                }
                            }
                        }
                        for k in seen {
                            if self.samples.len() < 5000 || self.samples.contains_key(&k) {
                                self.samples.entry(k).or_default()[index] += 1;
                            }
                        }
                    }
                    self.rows = rows;
                }
            }
        }
        if (visible || self.recording)
            && !self.freeze
            && self
                .last
                .is_none_or(|t| t.elapsed() >= Duration::from_secs(3))
        {
            let (tx, rx) = mpsc::channel();
            self.pending = Some(rx);
            std::thread::spawn(move || {
                let _ = tx.send(scan());
            });
        }
    }
    pub fn show(&mut self, ui: &mut Ui) {
        ui.horizontal_wrapped(|ui| {
            ui.selectable_value(&mut self.discovery, false, "Sockets");
            ui.selectable_value(&mut self.discovery, true, "Discovery");
            if ui
                .button(if self.freeze {
                    "Resume scans"
                } else {
                    "Freeze"
                })
                .clicked()
            {
                self.freeze = !self.freeze;
                self.last = None;
            }
            if ui.button("Refresh").clicked() {
                self.last = None;
                self.freeze = false;
            }
            if let Some(t) = self.last {
                ui.weak(format!(
                    "{} sockets   {}s ago",
                    self.rows.len(),
                    t.elapsed().as_secs()
                ));
            }
        });
        if !self.error.is_empty() {
            ui.colored_label(eg::Color32::LIGHT_RED, &self.error);
        }
        if self.discovery {
            ui.horizontal_wrapped(|ui| {
                if ui
                    .button(if self.recording {
                        "Stop session"
                    } else {
                        "New session"
                    })
                    .clicked()
                {
                    self.recording = !self.recording;
                    if self.recording {
                        self.samples.clear();
                        self.counts = [0; 2];
                        self.ad = false;
                        self.freeze = false;
                        self.last = None;
                    }
                }
                ui.selectable_value(
                    &mut self.ad,
                    false,
                    format!("Playback ({})", self.counts[0]),
                );
                ui.selectable_value(&mut self.ad, true, format!("Ad break ({})", self.counts[1]));
            });
            ui.weak("Process and IP  /  snapshots during playback vs. ad breaks");
            ui.text_edit_singleline(&mut self.search);
            let mut results = self
                .samples
                .iter()
                .filter(|(k, _)| k.to_lowercase().contains(&self.search.to_lowercase()))
                .collect::<Vec<_>>();
            results.sort_by_key(|(_, v)| (v[0] != 0, std::cmp::Reverse(v[1])));
            for (k, v) in results {
                ui.horizontal_wrapped(|ui| {
                    ui.monospace(format!("{:4}   {:4}", v[0], v[1]));
                    ui.label(k);
                });
            }
            return;
        }
        ui.horizontal_wrapped(|ui| {
            ui.add(
                eg::TextEdit::singleline(&mut self.search)
                    .desired_width(175.)
                    .hint_text("Process, PID, IP, port"),
            );
            for (i, p) in ["All", "TCP", "UDP"].iter().enumerate() {
                ui.selectable_value(&mut self.protocol, i, *p);
            }
            ui.checkbox(&mut self.listeners, "Include unconnected");
            ui.checkbox(&mut self.past, "History");
            if ui.button("Clear history").clicked() {
                self.history.clear();
            }
        });
        if let Some(s) = self.selected.clone() {
            ui.separator();
            ui.horizontal_wrapped(|ui| {
                ui.strong(format!("{} ({})", s.name, s.pid));
                ui.label(format!("{}   {}   {}", s.protocol, s.local, s.state));
                if let Some(peer) = s.peer {
                    ui.monospace(peer.to_string());
                    if ui.button("Copy IP").clicked() {
                        ui.ctx().copy_text(peer.ip().to_string());
                    }
                    if ui
                        .add_enabled(peer.is_ipv4(), eg::Button::new("Draft rule"))
                        .clicked()
                    {
                        self.draft = peer.ip().to_string();
                        self.jump = true;
                    }
                }
                if ui.button("Close").clicked() {
                    self.selected = None;
                }
            });
        }
        ui.separator();
        ui.weak("Observed sockets only   /   Process, protocol, endpoint, state");
        let needle = self.search.to_lowercase();
        let current = self.rows.iter().map(|s| (None, s)).filter(|_| !self.past);
        let old = self
            .history
            .iter()
            .map(|(t, s)| (Some(t), s))
            .filter(|_| self.past);
        for (time, s) in current.chain(old) {
            if s.peer.is_none() && !self.listeners {
                continue;
            }
            if self.protocol != 0 && s.protocol != ["", "TCP", "UDP"][self.protocol] {
                continue;
            }
            let endpoint = s
                .peer
                .map(|a| a.to_string())
                .unwrap_or_else(|| s.local.clone());
            let label = format!(
                "{:<18} {:>6}   {}   {}   {}   {}",
                s.name,
                s.pid,
                s.protocol,
                endpoint,
                s.state,
                time.map(|t| format!("{}s ago", t.elapsed().as_secs()))
                    .unwrap_or_default()
            );
            if !label.to_lowercase().contains(&needle) {
                continue;
            }
            let selected = self.selected.as_ref() == Some(s);
            if ui
                .selectable_label(selected, eg::RichText::new(label).monospace())
                .clicked()
            {
                self.selected = Some(s.clone());
            }
        }
    }
    pub fn editor(&mut self, ui: &mut Ui, cfg: &mut Config) -> bool {
        ui.strong("New destination rule");
        ui.horizontal_wrapped(|ui| {
            ui.add(
                eg::TextEdit::singleline(&mut self.draft)
                    .desired_width(185.)
                    .hint_text("Hostname or IPv4"),
            );
            ui.selectable_value(&mut self.permit, false, "Block");
            ui.selectable_value(&mut self.permit, true, "Allow");
            eg::ComboBox::from_id_salt("duration")
                .selected_text(duration(self.lifetime))
                .show_ui(ui, |ui| {
                    for len in [0, 300, 900, 3600, 86400] {
                        ui.selectable_value(&mut self.lifetime, len, duration(len));
                    }
                });
        });
        ui.weak(
            "All connected browsers, not per process. IPs match literal URLs only. Allow wins.",
        );
        let host = self.draft.trim().to_ascii_lowercase();
        let valid = !host.is_empty()
            && !host.contains(['\n', '\r'])
            && rules::parse(&host).is_ok_and(|v| v.len() == 1);
        if ui
            .add_enabled(valid, eg::Button::new("Add to draft"))
            .clicked()
        {
            if self.lifetime == 0 {
                let target = if self.permit {
                    &mut cfg.allow
                } else {
                    &mut cfg.block
                };
                target.push('\n');
                target.push_str(&host);
            } else {
                cfg.timers.retain(|t| t.host != host);
                cfg.timers.push(Timer {
                    host,
                    allow: self.permit,
                    until: now() + self.lifetime,
                });
            }
            self.draft.clear();
            return true;
        }
        let mut remove = None;
        for (i, t) in cfg.timers.iter().enumerate() {
            ui.horizontal_wrapped(|ui| {
                ui.label(format!(
                    "{}   {}   {}s left",
                    if t.allow { "Allow" } else { "Block" },
                    t.host,
                    t.until.saturating_sub(now())
                ));
                if ui.small_button("Remove").clicked() {
                    remove = Some(i);
                }
            });
        }
        if let Some(i) = remove {
            cfg.timers.remove(i);
            return true;
        }
        false
    }
}
fn duration(seconds: u64) -> &'static str {
    match seconds {
        300 => "5 minutes",
        900 => "15 minutes",
        3600 => "1 hour",
        86400 => "24 hours",
        _ => "Permanent",
    }
}

#[test]
fn socket_fields() {
    let rows=parse("p14\ncFirefox\nf8\nPTCP\nn10.0.0.1:10->192.0.2.1:443\nTST=ESTABLISHED\nf9\nPUDP\nn[::1]:11->[::1]:12\np25\ncOther\nf3\nPTCP\nn*:80\nTST=LISTEN\n");
    assert_eq!(rows.len(), 3);
    assert!(rows
        .iter()
        .any(|s| s.name == "Firefox" && s.pid == 14 && s.peer.is_some_and(|p| p.is_ipv6())));
    assert!(rows
        .iter()
        .any(|s| s.state == "ESTABLISHED" && s.peer.unwrap().port() == 443));
    assert!(rows.iter().any(|s| s.name == "Other" && s.peer.is_none()));
}
