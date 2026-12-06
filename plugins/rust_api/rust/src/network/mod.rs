#[cfg(target_os = "linux")]
mod linux;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(any(target_os = "linux", test))]
#[cfg_attr(not(target_os = "linux"), allow(dead_code))]
mod netlink;
#[cfg(any(target_os = "linux", test))]
#[cfg_attr(not(target_os = "linux"), allow(dead_code))]
mod procfs;
#[cfg(windows)]
mod windows;

use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use flutter_rust_bridge::for_generated::SseCodec;

use crate::api::network::NetworkState;
use crate::frb_generated::StreamSink;

/// One switch reaches the OS as a burst of interface, address and route
/// notifications. Kept short because a late report leaves the Core resolving
/// with the old network's DNS cache, while an extra one costs only a cache
/// clear: a staged Linux reconnect (link, DHCP, router advertisement) may
/// report once per stage.
const QUIET: Duration = Duration::from_millis(300);
const MAX_DELAY: Duration = Duration::from_secs(1);

enum Signal {
    Listen,
    Changed,
    Resumed,
}

static SINK: Mutex<Option<StreamSink<NetworkState, SseCodec>>> = Mutex::new(None);
static SIGNALS: OnceLock<Option<Sender<Signal>>> = OnceLock::new();

pub fn listen(sink: StreamSink<NetworkState, SseCodec>) {
    if let Ok(mut current) = SINK.lock() {
        *current = Some(sink);
    }
    if let Some(signals) = SIGNALS.get_or_init(start) {
        let _ = signals.send(Signal::Listen);
    }
}

#[cfg_attr(
    not(any(target_os = "linux", target_os = "macos", windows)),
    allow(dead_code)
)]
#[derive(Clone)]
pub struct Notifier(Sender<Signal>);

impl Notifier {
    pub fn changed(&self) {
        let _ = self.0.send(Signal::Changed);
    }
}

/// A wake from sleep, which the window that receives power broadcasts reports.
/// The adapters reconnect after it, so it settles like a change.
#[cfg(windows)]
pub fn resumed() {
    if let Some(Some(signals)) = SIGNALS.get() {
        Notifier(signals.clone()).resumed();
    }
}

#[cfg(windows)]
impl Notifier {
    /// The power broadcast and the frozen-thread check may both see one wake.
    pub fn resumed(&self) {
        let mut last = LAST_WAKE
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if claim_wake(&mut last, platform::uptime()) {
            let _ = self.0.send(Signal::Resumed);
        }
    }
}

const WAKE_REPEAT: Duration = Duration::from_secs(10);
const FROZEN_SLACK: Duration = Duration::from_secs(30);

#[cfg_attr(not(windows), allow(dead_code))]
static LAST_WAKE: Mutex<Option<Duration>> = Mutex::new(None);

#[cfg_attr(not(windows), allow(dead_code))]
fn claim_wake(last: &mut Option<Duration>, now: Duration) -> bool {
    if last.is_some_and(|at| now.saturating_sub(at) < WAKE_REPEAT) {
        return false;
    }
    *last = Some(now);
    true
}

/// Modern Standby freezes desktop apps and wakes them with no power broadcast;
/// a thread frozen through it finds GetTickCount64 far past its own sleep.
#[cfg_attr(not(windows), allow(dead_code))]
fn slept_through(before: Duration, after: Duration, interval: Duration) -> bool {
    after.saturating_sub(before) >= interval + FROZEN_SLACK
}

fn start() -> Option<Sender<Signal>> {
    let (sender, receiver) = mpsc::channel();
    #[cfg(any(target_os = "linux", target_os = "macos", windows))]
    platform::watch(Notifier(sender.clone()));
    std::thread::Builder::new()
        .name("network-watch".to_owned())
        .spawn(move || run(receiver))
        .ok()?;
    Some(sender)
}

fn run(receiver: Receiver<Signal>) {
    while let Ok(signal) = receiver.recv() {
        let mut resumed = matches!(signal, Signal::Resumed);
        if !matches!(signal, Signal::Listen) {
            match settle(&receiver, QUIET, MAX_DELAY) {
                Some(woke) => resumed |= woke,
                None => return,
            }
        }
        let Some(mut state) = platform::state() else {
            continue;
        };
        state.resumed = resumed;
        if let Ok(sink) = SINK.lock() {
            if let Some(sink) = sink.as_ref() {
                let _ = sink.add(state);
            }
        }
    }
}

/// Waits until `quiet` passes without a signal, or `max` since the first one,
/// and answers whether a wake came in meanwhile; None once every sender is gone.
fn settle(receiver: &Receiver<Signal>, quiet: Duration, max: Duration) -> Option<bool> {
    let deadline = Instant::now() + max;
    let mut resumed = false;
    loop {
        let wait = quiet.min(deadline.saturating_duration_since(Instant::now()));
        if wait.is_zero() {
            return Some(resumed);
        }
        match receiver.recv_timeout(wait) {
            Ok(signal) => resumed |= matches!(signal, Signal::Resumed),
            Err(RecvTimeoutError::Timeout) => return Some(resumed),
            Err(RecvTimeoutError::Disconnected) => return None,
        }
    }
}

#[cfg(any(target_os = "linux", target_os = "macos", windows))]
mod platform {
    #[cfg(target_os = "linux")]
    pub use super::linux::{state, watch};
    #[cfg(target_os = "macos")]
    pub use super::macos::{state, watch};
    #[cfg(windows)]
    pub use super::windows::{state, uptime, watch};
}

#[cfg(not(any(target_os = "linux", target_os = "macos", windows)))]
mod platform {
    pub fn state() -> Option<super::NetworkState> {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settles_once_the_burst_goes_quiet() {
        let (sender, receiver) = mpsc::channel();
        let started = Instant::now();
        let burst = std::thread::spawn(move || {
            for _ in 0..5 {
                sender.send(Signal::Changed).unwrap();
                std::thread::sleep(Duration::from_millis(20));
            }
            sender
        });
        assert_eq!(
            settle(&receiver, Duration::from_millis(80), Duration::from_secs(5)),
            Some(false)
        );
        let elapsed = started.elapsed();
        assert!(elapsed >= Duration::from_millis(160), "{elapsed:?}");
        drop(burst.join());
    }

    #[test]
    fn a_burst_that_never_stops_settles_at_the_cap() {
        let (sender, receiver) = mpsc::channel();
        let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let flag = stop.clone();
        let burst = std::thread::spawn(move || {
            while !flag.load(std::sync::atomic::Ordering::Relaxed) {
                let _ = sender.send(Signal::Changed);
                std::thread::sleep(Duration::from_millis(10));
            }
        });
        let started = Instant::now();
        assert!(settle(
            &receiver,
            Duration::from_millis(50),
            Duration::from_millis(200)
        )
        .is_some());
        assert!(started.elapsed() < Duration::from_millis(400));
        stop.store(true, std::sync::atomic::Ordering::Relaxed);
        burst.join().unwrap();
    }

    #[test]
    fn stops_when_the_watchers_are_gone() {
        let (sender, receiver) = mpsc::channel::<Signal>();
        drop(sender);
        assert_eq!(
            settle(&receiver, Duration::from_millis(50), Duration::from_secs(1)),
            None
        );
    }

    #[test]
    fn one_wake_is_claimed_once() {
        let mut last = None;
        let at = Duration::from_secs(1000);
        assert!(claim_wake(&mut last, at));
        assert!(!claim_wake(&mut last, at + Duration::from_secs(2)));
        assert!(!claim_wake(&mut last, at + Duration::from_millis(9_999)));
        assert!(claim_wake(&mut last, at + Duration::from_secs(10)));
        assert!(!claim_wake(&mut last, at + Duration::from_secs(11)));
    }

    #[test]
    fn a_frozen_thread_reads_as_a_wake() {
        let interval = Duration::from_secs(10);
        let before = Duration::from_secs(500);
        for late in [0, 1, 5, 29] {
            let after = before + interval + Duration::from_secs(late);
            assert!(!slept_through(before, after, interval), "{late}");
        }
        assert!(slept_through(
            before,
            before + Duration::from_secs(40),
            interval
        ));
        assert!(slept_through(
            before,
            before + Duration::from_secs(3600),
            interval
        ));
        assert!(!slept_through(before, Duration::ZERO, interval));
    }

    #[test]
    fn a_wake_inside_the_burst_is_kept() {
        let (sender, receiver) = mpsc::channel();
        sender.send(Signal::Changed).unwrap();
        sender.send(Signal::Resumed).unwrap();
        sender.send(Signal::Changed).unwrap();
        assert_eq!(
            settle(&receiver, Duration::from_millis(30), Duration::from_secs(1)),
            Some(true)
        );
        drop(sender);
    }
}
