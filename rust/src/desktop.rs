use crate::{
    engine::{self, Config, Engine, List},
    rules,
    services::{self, State},
};
use eframe::egui::{self as eg, Color32, RichText, Ui};
use std::{
    collections::BTreeSet,
    path::PathBuf,
    process::Command,
    sync::{mpsc, Arc, Mutex},
    time::Duration,
};
const GREEN: Color32 = Color32::from_rgb(101, 225, 181);
const GOLD: Color32 = Color32::from_rgb(247, 187, 99);
const TABS: [&str; 6] = [
    "Dashboard",
    "Live Feed",
    "Lists",
    "Custom Rules",
    "Network Monitor",
    "Settings",
];
type Download = mpsc::Receiver<Result<BTreeSet<String>, String>>;
struct App {
    monitor: crate::monitor::Monitor,
    root: PathBuf,
    key: String,
    state: State,
    cfg: Config,
    tab: usize,
    msg: String,
    bridge: bool,
    retry: std::time::Instant,
    dns: Option<mpsc::Sender<()>>,
    probe: String,
    query: String,
    url: String,
    download: Option<(usize, Download)>,
    allow: bool,
    dirty: bool,
}
pub fn run() -> eframe::Result {
    let options = eframe::NativeOptions {
        viewport: eg::ViewportBuilder::default()
            .with_inner_size([1080., 745.])
            .with_min_inner_size([760., 530.]),
        ..Default::default()
    };
    eframe::run_native(
        "StreamGuard Rust",
        options,
        Box::new(|cc| {
            cc.egui_ctx.set_visuals(eg::Visuals::dark());
            cc.egui_ctx
                .set_pixels_per_point(cc.egui_ctx.pixels_per_point() * 1.12);
            let root = PathBuf::from(std::env::var_os("HOME").unwrap())
                .join("Library/Application Support/StreamGuard Rust");
            let key = services::secret(&root)?;
            let cfg = Config::load(&root)?;
            let state = Arc::new(Mutex::new(Engine::new(
                cfg.policy().map_err(std::io::Error::other)?,
            )));
            let bridge = services::bridge(state.clone(), key.clone()).is_ok();
            Ok(Box::new(App {
                root,
                key,
                cfg,
                state,
                bridge,
                retry: std::time::Instant::now(),
                tab: 0,
                msg: "".into(),
                dns: None,
                probe: "ads.doubleclick.net".into(),
                query: String::new(),
                url: String::new(),
                download: None,
                allow: false,
                dirty: false,
                monitor: Default::default(),
            }))
        }),
    )
}
impl App {
    fn save(&mut self, export: bool) {
        let result = self.cfg.policy().and_then(|policy| {
            self.cfg.save(&self.root).map_err(|e| e.to_string())?;
            self.state.lock().unwrap().policy = policy;
            self.dirty = false;
            if export {
                let e = self.state.lock().unwrap();
                rules::export(
                    &self.root,
                    &e.policy.compiled[..e.policy.permanent],
                    &self.key,
                    e.policy.paused,
                )
                .map_err(|e| format!("Saved, export failed: {e}"))?;
            }
            Ok(())
        });
        self.msg = match result {
            Ok(()) if export => "Exported Brave and Firefox extensions".into(),
            Ok(()) => "Saved".into(),
            Err(e) => e,
        };
    }
    fn dashboard(&mut self, ui: &mut Ui) {
        ui.horizontal(|ui| {
            let paused = self.state.lock().unwrap().policy.paused;
            if ui
                .button(if paused {
                    "Resume filtering"
                } else {
                    "Pause filtering"
                })
                .clicked()
            {
                let mut e = self.state.lock().unwrap();
                match Config::load(&self.root).and_then(|mut c| {
                    c.paused = !paused;
                    c.save(&self.root)
                }) {
                    Ok(()) => {
                        self.cfg.paused = !paused;
                        e.policy.paused = !paused;
                        self.msg = "Browser sync pending".into();
                    }
                    Err(err) => self.msg = err.to_string(),
                }
            }
            if paused {
                ui.colored_label(GOLD, "Paused");
            }
        });
        let e = self.state.lock().unwrap();
        ui.add_space(8.);
        ui.columns(3, |cols| {
            for (col, (label, value)) in cols.iter_mut().zip([
                ("Blocked hosts", e.policy.hosts.len() as u64),
                ("Block events", e.blocked),
                ("DNS requests", e.dns),
            ]) {
                col.label(label);
                col.label(
                    RichText::new(value.to_string())
                        .size(27.)
                        .color(GREEN)
                        .strong(),
                );
            }
        });
        ui.separator();
        ui.strong("Connections");
        eg::Grid::new("browsers")
            .spacing([25., 10.])
            .show(ui, |ui| {
                for name in ["Firefox", "Brave"] {
                    ui.label(name);
                    if let Some((time, rev, paused)) = e.clients.get(name) {
                        let age = time.elapsed().as_secs();
                        let (color, text) = if age > 150 {
                            (GOLD, "No recent sync")
                        } else if rev.starts_with("legacy-") {
                            (GOLD, "Reload 2.1 extension")
                        } else if *rev != e.policy.revision || (e.policy.paused && !paused) {
                            (GOLD, "Sync pending")
                        } else if *paused {
                            (GOLD, "Paused")
                        } else {
                            (GREEN, "Rules acknowledged")
                        };
                        ui.colored_label(color, text);
                        ui.weak(format!("{}s ago", age));
                    } else {
                        ui.weak("Not connected");
                    }
                    ui.end_row();
                }
                ui.label("Local DNS");
                ui.label(if self.dns.is_some() {
                    "127.0.0.1:15353"
                } else {
                    "Off"
                });
                if e.dns > 0 {
                    ui.label(format!(
                        "{:.1}% blocked",
                        100. * e.dns_block as f64 / e.dns as f64
                    ));
                }
                ui.end_row();
            });
        ui.separator();
        ui.strong("Top blocked hosts");
        let mut top = e.top.iter().collect::<Vec<_>>();
        top.sort_unstable_by_key(|(_, n)| std::cmp::Reverse(**n));
        if top.is_empty() {
            ui.weak("No block events reported");
        }
        for (name, count) in top.into_iter().take(6) {
            ui.horizontal(|ui| {
                ui.colored_label(GREEN, count.to_string());
                ui.label(name);
            });
        }
    }
    fn feed(&mut self, ui: &mut Ui) {
        let mut e = self.state.lock().unwrap();
        ui.horizontal(|ui| {
            ui.add(eg::TextEdit::singleline(&mut self.query).hint_text("Filter hosts"));
            if ui.button("Clear feed").clicked() {
                e.feed.clear();
            }
        });
        ui.weak("Session only  /  Browser matches depend on debug feedback");
        ui.separator();
        eg::Grid::new("feed").striped(true).show(ui, |ui| {
            for (time, source, host, result) in e
                .feed
                .iter()
                .filter(|(_, _, h, _)| h.contains(self.query.trim()))
            {
                ui.weak(format!("{}s", time.elapsed().as_secs()));
                ui.label(source);
                ui.label(result);
                ui.add(eg::Label::new(host).truncate()).on_hover_text(host);
                ui.end_row();
            }
        });
    }
    fn lists(&mut self, ui: &mut Ui) {
        let busy = self.download.is_some();
        let mut remove = None;
        let mut refresh = None;
        for (i, l) in self.cfg.lists.iter_mut().enumerate() {
            ui.horizontal(|ui| {
                if ui
                    .add_enabled(
                        !l.hosts.is_empty(),
                        eg::Checkbox::new(&mut l.enabled, format!("{} hosts", l.hosts.len())),
                    )
                    .changed()
                {
                    self.dirty = true;
                }
                if ui
                    .add_enabled(
                        !busy,
                        eg::Button::new(if l.hosts.is_empty() {
                            "Download"
                        } else {
                            "Refresh"
                        }),
                    )
                    .clicked()
                {
                    refresh = Some(i);
                }
                if ui.add_enabled(!busy, eg::Button::new("Remove")).clicked() {
                    remove = Some(i);
                }
            });
            ui.weak(&l.url);
            ui.separator();
        }
        if let Some(i) = remove {
            self.cfg.lists.remove(i);
            self.dirty = true;
        }
        ui.horizontal(|ui| {
            ui.add(eg::TextEdit::singleline(&mut self.url).hint_text("HTTPS hosts list URL"));
            if ui
                .add_enabled(
                    !busy
                        && self.url.starts_with("https://")
                        && !self.cfg.lists.iter().any(|l| l.url == self.url),
                    eg::Button::new("Add list"),
                )
                .clicked()
            {
                self.cfg.lists.push(List {
                    url: std::mem::take(&mut self.url),
                    hosts: Default::default(),
                    enabled: false,
                });
                self.dirty = true;
            }
        });
        if let Some(i) = refresh {
            let (tx, rx) = mpsc::channel();
            let url = self.cfg.lists[i].url.clone();
            std::thread::spawn(move || {
                let _ = tx.send(engine::download(&url));
            });
            self.download = Some((i, rx));
        }
        if busy {
            ui.spinner();
        }
    }
    fn custom(&mut self, ui: &mut Ui) {
        if self.monitor.editor(ui, &mut self.cfg) {
            self.dirty = true;
            self.allow = self.monitor.permit;
        }
        ui.separator();
        ui.horizontal(|ui| {
            ui.selectable_value(&mut self.allow, false, "Block");
            ui.selectable_value(&mut self.allow, true, "Allow");
        });
        let input = if self.allow {
            &mut self.cfg.allow
        } else {
            &mut self.cfg.block
        };
        ui.label("Hostnames or literal IPv4 addresses");
        eg::ScrollArea::vertical()
            .id_salt("editor")
            .max_height(190.)
            .show(ui, |ui| {
                if ui
                    .add(
                        eg::TextEdit::multiline(input)
                            .code_editor()
                            .desired_rows(9)
                            .desired_width(f32::INFINITY),
                    )
                    .changed()
                {
                    self.dirty = true;
                }
            });
        if let Err(err) = rules::parse(input) {
            ui.colored_label(GOLD, err);
        }
        ui.separator();
        ui.strong("Saved policy check");
        ui.text_edit_singleline(&mut self.probe);
        let e = self.state.lock().unwrap();
        let host = self.probe.trim().trim_end_matches('.').to_ascii_lowercase();
        if e.policy.blocked(&host) {
            ui.colored_label(GOLD, "Block match");
        } else {
            ui.colored_label(GREEN, "Allowed");
        }
    }
    fn settings(&mut self, ui: &mut Ui) {
        ui.strong("Local DNS  /  UDP 127.0.0.1:15353");
        ui.horizontal(|ui| {
            ui.label("Upstream IPv4");
            if ui.text_edit_singleline(&mut self.cfg.upstream).changed() {
                self.dirty = true;
            }
        });
        if self.dns.is_some() {
            if ui.button("Stop DNS").clicked() {
                self.dns.take();
            }
        } else if ui
            .add_enabled(!self.dirty, eg::Button::new("Start DNS"))
            .clicked()
        {
            match services::start_dns(self.state.clone()) {
                Ok(tx) => self.dns = Some(tx),
                Err(e) => self.msg = e.to_string(),
            }
        }
        ui.weak("Opt-in clients only. System DNS is unchanged.");
        ui.separator();
        ui.strong("Browser sync");
        ui.label(if self.bridge {
            "Listening on 127.0.0.1:38471"
        } else {
            "Unavailable"
        });
        ui.weak("Sync interval: 1 minute. Closing the app leaves the last browser rules in place.");
        ui.separator();
        if ui.button("Reset session statistics").clicked() {
            let mut e = self.state.lock().unwrap();
            e.top.clear();
            e.dns = 0;
            e.dns_block = 0;
            e.blocked = 0;
            e.feed.clear();
        }
    }
}
impl eframe::App for App {
    fn update(&mut self, ctx: &eg::Context, _: &mut eframe::Frame) {
        self.monitor.tick(self.tab == 4);
        if !self.bridge && self.retry.elapsed() >= Duration::from_secs(5) {
            self.retry = std::time::Instant::now();
            self.bridge = services::bridge(self.state.clone(), self.key.clone()).is_ok();
        }
        self.cfg.timers.retain(|t| t.until > engine::now());
        ctx.request_repaint_after(Duration::from_secs(1));
        if let Some((i, rx)) = &self.download {
            if let Ok(result) = rx.try_recv() {
                match result {
                    Ok(hosts) => {
                        let l = &mut self.cfg.lists[*i];
                        l.hosts = hosts;
                        l.enabled = true;
                        self.dirty = true;
                        self.msg = "List downloaded".into();
                    }
                    Err(e) => self.msg = e,
                }
                self.download = None;
            }
        }
        eg::SidePanel::left("nav")
            .exact_width(150.)
            .resizable(false)
            .frame(
                eg::Frame::new()
                    .fill(Color32::from_rgb(19, 21, 25))
                    .inner_margin(14),
            )
            .show(ctx, |ui| {
                ui.spacing_mut().item_spacing.y = 12.;
                ui.label(RichText::new("StreamGuard").strong().size(18.).color(GREEN));
                ui.weak("RUST   /   2.1 ALPHA");
                if self.monitor.recording() {
                    ui.colored_label(GOLD, "Discovery running");
                }
                ui.add_space(20.);
                for (i, name) in TABS.iter().enumerate() {
                    if ui
                        .add_sized([120., 31.], eg::SelectableLabel::new(self.tab == i, *name))
                        .clicked()
                    {
                        self.tab = i;
                    }
                }
            });
        eg::CentralPanel::default()
            .frame(
                eg::Frame::new()
                    .inner_margin(20)
                    .fill(Color32::from_rgb(31, 33, 38)),
            )
            .show(ctx, |ui| {
                ui.spacing_mut().item_spacing = eg::vec2(9., 10.);
                ui.spacing_mut().button_padding = eg::vec2(10., 7.);
                ui.heading(TABS[self.tab]);
                if !self.bridge {
                    ui.colored_label(GOLD, "Desktop sync unavailable: port in use");
                }
                ui.separator();
                eg::ScrollArea::vertical()
                    .id_salt(self.tab)
                    .max_height(ui.available_height() - 85.)
                    .auto_shrink([false, false])
                    .show(ui, |ui| match self.tab {
                        0 => self.dashboard(ui),
                        1 => self.feed(ui),
                        2 => self.lists(ui),
                        3 => self.custom(ui),
                        4 => {
                            self.monitor.show(ui);
                            if self.monitor.take_draft() {
                                self.tab = 3;
                            }
                        }
                        _ => self.settings(ui),
                    });
                ui.separator();
                ui.horizontal_wrapped(|ui| {
                    if ui
                        .add_enabled(
                            self.dirty,
                            eg::Button::new("Apply changes").fill(Color32::from_rgb(24, 100, 83)),
                        )
                        .clicked()
                    {
                        self.save(false)
                    }
                    if ui.button("Export extensions").clicked() {
                        self.save(true)
                    }
                    if ui.button("Show in Finder").clicked() {
                        if let Err(e) = Command::new("open").arg(&self.root).spawn() {
                            self.msg = e.to_string();
                        }
                    }
                });
                ui.colored_label(
                    if self.dirty {
                        GOLD
                    } else {
                        Color32::LIGHT_GRAY
                    },
                    if self.dirty {
                        format!("Unsaved  /  {}", self.msg)
                    } else {
                        self.msg.clone()
                    },
                );
            });
    }
}
