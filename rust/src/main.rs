mod desktop;
mod engine;
mod monitor;
mod rules;
mod services;

fn main() -> eframe::Result {
    desktop::run()
}
