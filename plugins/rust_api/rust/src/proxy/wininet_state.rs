use std::collections::BTreeMap;

type Connection = Option<String>;

const DIRECT_FLAG: u32 = 1;
const MANUAL_PROXY_FLAG: u32 = 2;
const PAC_URL_FLAG: u32 = 4;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Settings {
    pub flags: u32,
    pub server: String,
    pub bypass: String,
    pub pac: String,
}

#[derive(Debug, Clone)]
pub(crate) enum Desired {
    Manual {
        flags: u32,
        server: String,
        bypass: String,
    },
    Pac {
        flags: u32,
        url: String,
    },
}

#[derive(Debug, Clone, Copy)]
pub(crate) enum WriteFields {
    Manual,
    Pac,
    All,
}

impl Desired {
    fn settings(&self, current: &Settings) -> Settings {
        match self {
            Self::Manual {
                flags,
                server,
                bypass,
            } => Settings {
                flags: *flags,
                server: server.clone(),
                bypass: bypass.clone(),
                ..current.clone()
            },
            Self::Pac { flags, url } => Settings {
                flags: *flags,
                pac: url.clone(),
                ..current.clone()
            },
        }
    }

    fn matches(&self, current: &Settings) -> bool {
        self.settings(current) == *current
    }

    fn is_active_target(&self, current: &Settings) -> bool {
        match self {
            Self::Manual { server, .. } => {
                current.flags & MANUAL_PROXY_FLAG != 0 && &current.server == server
            }
            Self::Pac { url, .. } => current.flags & PAC_URL_FLAG != 0 && &current.pac == url,
        }
    }

    fn fields(&self) -> WriteFields {
        match self {
            Self::Manual { .. } => WriteFields::Manual,
            Self::Pac { .. } => WriteFields::Pac,
        }
    }
}

pub(crate) trait Backend {
    fn connections(&mut self) -> Option<Vec<Connection>>;
    fn read(&mut self, connection: &Connection) -> Option<Settings>;
    fn write(&mut self, connection: &Connection, settings: &Settings, fields: WriteFields) -> bool;
    fn notify(&mut self) -> bool;
    fn restoration(&mut self, original: &Settings) -> Settings;
    /// Called with every connection's original and target before a write
    /// replaces one, so a killed process can be undone at the next start.
    fn remember(&mut self, _saved: &[super::wininet_journal::Saved]) {}
}

#[derive(Debug, Clone)]
enum Pending {
    Apply(Settings),
    Restore(Settings),
}

#[derive(Debug)]
struct Record {
    original: Settings,
    confirmed: Option<Settings>,
    pending: Option<Pending>,
}

impl Record {
    fn new(mut original: Settings, desired: &Desired) -> Self {
        let confirmed = desired
            .is_active_target(&original)
            .then(|| original.clone());
        if confirmed.is_some() {
            original.flags = DIRECT_FLAG;
        }
        Self {
            original,
            confirmed,
            pending: None,
        }
    }

    fn reconcile(&mut self, current: &Settings) -> bool {
        let Some(pending) = &self.pending else {
            return true;
        };
        match pending {
            Pending::Apply(target) if current == target => self.confirmed = Some(current.clone()),
            Pending::Restore(target) if current == target => self.confirmed = None,
            _ if self.confirmed.as_ref() == Some(current) => {}
            _ if current == &self.original => self.confirmed = None,
            _ => return false,
        }
        self.pending = None;
        true
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OwnershipStatus {
    Inactive,
    Owned,
    Mismatch,
    Unknown,
    PartiallyApplied,
}

#[derive(Debug, Clone)]
pub struct OwnershipSnapshot {
    pub generation: u64,
    pub status: OwnershipStatus,
    pub owned_count: u32,
    pub mismatch_count: u32,
    pub unknown_count: u32,
    pub partial_count: u32,
}

#[derive(Debug)]
pub(crate) struct State {
    records: BTreeMap<Connection, Record>,
    desired: Option<Desired>,
    generation: u64,
    notify_pending: bool,
}

impl State {
    pub const fn new() -> Self {
        Self {
            records: BTreeMap::new(),
            desired: None,
            generation: 0,
            notify_pending: false,
        }
    }

    /// What a restart needs to undo the writes still owed: each connection's
    /// original and the target this process put (or is putting) there.
    pub fn saved(&self) -> Vec<super::wininet_journal::Saved> {
        self.records
            .iter()
            .filter_map(|(name, record)| {
                let target = match &record.pending {
                    Some(Pending::Apply(target)) => Some(target.clone()),
                    _ => record.confirmed.clone(),
                }?;
                Some(super::wininet_journal::Saved {
                    connection: name.clone(),
                    original: record.original.clone(),
                    target,
                })
            })
            .collect()
    }

    /// Takes over what a killed earlier run still owed, so connecting again
    /// over its leftover target keeps that run's original instead of taking
    /// our own proxy for the original. Only into an empty state.
    pub fn adopt(&mut self, saved: Vec<super::wininet_journal::Saved>) {
        if !self.records.is_empty() {
            return;
        }
        for item in saved {
            self.records.insert(
                item.connection,
                Record {
                    original: item.original,
                    confirmed: Some(item.target),
                    pending: None,
                },
            );
        }
    }

    pub fn has_debt(&self) -> bool {
        !self.records.is_empty() || self.notify_pending
    }

    pub fn start(&mut self, backend: &mut impl Backend, desired: Desired) -> bool {
        self.generation = self.generation.wrapping_add(1);
        self.desired = Some(desired.clone());
        self.apply(backend, &desired)
    }

    pub fn refresh(&mut self, backend: &mut impl Backend, generation: u64) -> bool {
        if self.generation != generation {
            return false;
        }
        let Some(desired) = self.desired.clone() else {
            return false;
        };
        if self.observe(backend).status != OwnershipStatus::Mismatch {
            return false;
        }
        self.generation = self.generation.wrapping_add(1);
        self.apply(backend, &desired)
    }

    fn apply(&mut self, backend: &mut impl Backend, desired: &Desired) -> bool {
        let Some(connections) = backend.connections() else {
            return false;
        };
        if connections.is_empty() {
            return false;
        }
        self.records.retain(|name, _| connections.contains(name));
        let mut applied = true;
        for name in connections {
            let Some(current) = backend.read(&name) else {
                applied = false;
                continue;
            };
            let record = self
                .records
                .entry(name.clone())
                .or_insert_with(|| Record::new(current.clone(), desired));
            if !record.reconcile(&current) {
                applied = false;
                continue;
            }
            if record.confirmed.as_ref() != Some(&current) {
                record.original = current.clone();
                record.confirmed = None;
            }
            let target = desired.settings(&current);
            if current == target {
                record.confirmed = Some(current);
                continue;
            }
            record.pending = Some(Pending::Apply(target.clone()));
            self.notify_pending = true;
            backend.remember(&self.saved());
            backend.write(&name, &target, desired.fields());
            let Some(actual) = backend.read(&name) else {
                applied = false;
                continue;
            };
            if let Some(record) = self.records.get_mut(&name) {
                record.reconcile(&actual);
            }
            applied &= actual == target;
        }
        let notified = self.notify(backend);
        applied && notified
    }

    pub fn stop(&mut self, backend: &mut impl Backend) -> bool {
        self.generation = self.generation.wrapping_add(1);
        self.desired = None;
        if !self.records.is_empty() {
            let Some(connections) = backend.connections() else {
                return false;
            };
            self.records.retain(|name, _| connections.contains(name));
            for name in connections {
                let Some(record) = self.records.get_mut(&name) else {
                    continue;
                };
                let Some(current) = backend.read(&name) else {
                    continue;
                };
                if !record.reconcile(&current) {
                    continue;
                }
                if record.confirmed.as_ref() != Some(&current) {
                    self.records.remove(&name);
                    continue;
                }
                let target = backend.restoration(&record.original);
                if target == current {
                    self.records.remove(&name);
                    continue;
                }
                record.pending = Some(Pending::Restore(target.clone()));
                self.notify_pending = true;
                backend.write(&name, &target, WriteFields::All);
                let Some(actual) = backend.read(&name) else {
                    continue;
                };
                record.reconcile(&actual);
                if actual == target {
                    self.records.remove(&name);
                }
            }
        }
        let notified = self.notify(backend);
        self.records.is_empty() && notified
    }

    fn notify(&mut self, backend: &mut impl Backend) -> bool {
        if self.notify_pending && backend.notify() {
            self.notify_pending = false;
        }
        !self.notify_pending
    }

    pub fn observe(&self, backend: &mut impl Backend) -> OwnershipSnapshot {
        let mut snapshot = OwnershipSnapshot {
            generation: self.generation,
            status: OwnershipStatus::Inactive,
            owned_count: 0,
            mismatch_count: 0,
            unknown_count: 0,
            partial_count: 0,
        };
        let Some(desired) = &self.desired else {
            if self.has_debt() {
                snapshot.status = OwnershipStatus::PartiallyApplied;
            }
            return snapshot;
        };
        let Some(connections) = backend.connections() else {
            snapshot.status = OwnershipStatus::Unknown;
            snapshot.unknown_count = 1;
            return snapshot;
        };
        if connections.is_empty() {
            snapshot.unknown_count += 1;
        }
        for name in connections {
            let Some(current) = backend.read(&name) else {
                snapshot.unknown_count += 1;
                continue;
            };
            let Some(record) = self.records.get(&name) else {
                snapshot.partial_count += 1;
                continue;
            };
            if record.pending.is_some() {
                snapshot.unknown_count += 1;
                continue;
            }
            match &record.confirmed {
                Some(confirmed) if desired.matches(confirmed) => {
                    if &current == confirmed {
                        snapshot.owned_count += 1;
                    } else {
                        snapshot.mismatch_count += 1;
                    }
                }
                _ => snapshot.partial_count += 1,
            }
        }
        if self.notify_pending {
            snapshot.partial_count += 1;
        }
        snapshot.status = if snapshot.unknown_count > 0 {
            OwnershipStatus::Unknown
        } else if snapshot.partial_count > 0 {
            OwnershipStatus::PartiallyApplied
        } else if snapshot.mismatch_count > 0 {
            OwnershipStatus::Mismatch
        } else {
            OwnershipStatus::Owned
        };
        snapshot
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::VecDeque;

    #[derive(Clone)]
    enum Write {
        Apply,
        Reject,
        ApplyButFail,
        LoseReadback,
        Partial,
        ExternalPacBeforeApply,
    }

    struct Fake {
        values: BTreeMap<Connection, Settings>,
        failures: BTreeMap<Connection, usize>,
        writes: Vec<(Connection, Settings)>,
        outcomes: BTreeMap<Connection, VecDeque<Write>>,
        enumerate_fails: bool,
        notify_failures: usize,
        notifications: usize,
    }

    fn ras() -> Connection {
        Some("REDACTED_RAS".into())
    }
    fn original(port: u16) -> Settings {
        Settings {
            flags: 3,
            server: format!("example.com:{port}"),
            bypass: "<local>".into(),
            pac: "https://example.com/original.pac".into(),
        }
    }
    fn manual(port: u16) -> Desired {
        Desired::Manual {
            flags: 3,
            server: format!("127.0.0.1:{port}"),
            bypass: "localhost".into(),
        }
    }
    fn pac(revision: u32) -> Desired {
        Desired::Pac {
            flags: 5,
            url: format!("http://127.0.0.1:34567/flclash.pac?v={revision}"),
        }
    }
    impl Fake {
        fn new() -> Self {
            Self {
                values: BTreeMap::from([(None, original(8080)), (ras(), original(8081))]),
                failures: BTreeMap::new(),
                writes: Vec::new(),
                outcomes: BTreeMap::new(),
                enumerate_fails: false,
                notify_failures: 0,
                notifications: 0,
            }
        }
        fn next(&mut self, name: Connection, outcome: Write) {
            self.outcomes.entry(name).or_default().push_back(outcome);
        }
    }
    impl Backend for Fake {
        fn connections(&mut self) -> Option<Vec<Connection>> {
            (!self.enumerate_fails).then(|| self.values.keys().cloned().collect())
        }
        fn read(&mut self, name: &Connection) -> Option<Settings> {
            if let Some(left) = self.failures.get_mut(name) {
                if *left > 0 {
                    *left -= 1;
                    return None;
                }
            }
            self.values.get(name).cloned()
        }
        fn write(&mut self, name: &Connection, value: &Settings, fields: WriteFields) -> bool {
            self.writes.push((name.clone(), value.clone()));
            let outcome = self
                .outcomes
                .get_mut(name)
                .and_then(VecDeque::pop_front)
                .unwrap_or(Write::Apply);
            match outcome {
                Write::Reject => false,
                Write::Partial => {
                    self.values.get_mut(name).unwrap().flags = value.flags;
                    false
                }
                _ => {
                    let actual = self.values.get_mut(name).unwrap();
                    if matches!(outcome, Write::ExternalPacBeforeApply) {
                        actual.pac = "https://example.com/external.pac".into();
                    }
                    actual.flags = value.flags;
                    if matches!(fields, WriteFields::Manual | WriteFields::All) {
                        actual.server = value.server.clone();
                        actual.bypass = value.bypass.clone();
                    }
                    if matches!(fields, WriteFields::Pac | WriteFields::All) {
                        actual.pac = value.pac.clone();
                    }
                    if matches!(outcome, Write::LoseReadback) {
                        self.failures.insert(name.clone(), 1);
                    }
                    !matches!(outcome, Write::ApplyButFail)
                }
            }
        }
        fn notify(&mut self) -> bool {
            self.notifications += 1;
            if self.notify_failures > 0 {
                self.notify_failures -= 1;
                false
            } else {
                true
            }
        }
        fn restoration(&mut self, value: &Settings) -> Settings {
            value.clone()
        }
    }

    #[test]
    fn an_adopted_record_keeps_the_killed_runs_original() {
        let mut fake = Fake::new();
        let leftover = manual(7890).settings(&original(8080));
        fake.values.insert(None, leftover.clone());
        let mut state = State::new();
        state.adopt(vec![super::super::wininet_journal::Saved {
            connection: None,
            original: original(8080),
            target: leftover,
        }]);
        assert!(state.start(&mut fake, manual(7890)));
        assert_eq!(state.saved()[0].original, original(8080));
        assert!(state.stop(&mut fake));
        assert_eq!(fake.values[&None], original(8080));
        assert!(state.saved().is_empty());
    }

    #[test]
    fn the_saved_record_is_written_before_the_first_write() {
        struct Remembering(Fake, Vec<usize>);
        impl Backend for Remembering {
            fn connections(&mut self) -> Option<Vec<Connection>> {
                self.0.connections()
            }
            fn read(&mut self, name: &Connection) -> Option<Settings> {
                self.0.read(name)
            }
            fn write(&mut self, name: &Connection, value: &Settings, fields: WriteFields) -> bool {
                assert!(!self.1.is_empty(), "written before it was remembered");
                self.0.write(name, value, fields)
            }
            fn notify(&mut self) -> bool {
                self.0.notify()
            }
            fn restoration(&mut self, value: &Settings) -> Settings {
                self.0.restoration(value)
            }
            fn remember(&mut self, saved: &[super::super::wininet_journal::Saved]) {
                self.1.push(saved.len());
            }
        }
        let mut backend = Remembering(Fake::new(), Vec::new());
        let mut state = State::new();
        assert!(state.start(&mut backend, manual(7890)));
        assert_eq!(backend.1, vec![1, 2]);
        assert_eq!(state.saved().len(), 2);
        assert_eq!(state.saved()[0].original, original(8080));
    }

    #[test]
    fn inherited_targets_restore_direct_even_when_the_listener_remains_alive() {
        for desired in [manual(7890), pac(1)] {
            let mut backend = Fake::new();
            for current in backend.values.values_mut() {
                *current = desired.settings(current);
            }
            let mut expected = backend.values.clone();
            for settings in expected.values_mut() {
                settings.flags = 1;
            }
            let mut state = State::new();
            assert!(state.start(&mut backend, desired));
            assert!(backend.writes.is_empty());
            assert!(state.stop(&mut backend));
            assert_eq!(backend.values, expected);
            assert!(!state.has_debt());
        }
    }

    #[test]
    fn an_inherited_target_keeps_its_restore_obligation_after_a_rejected_update() {
        let desired = manual(7890);
        let mut backend = Fake::new();
        for current in backend.values.values_mut() {
            *current = desired.settings(current);
            current.bypass = "example.com".into();
        }
        let mut expected = backend.values.clone();
        for settings in expected.values_mut() {
            settings.flags = 1;
        }
        backend.next(ras(), Write::Reject);
        let mut state = State::new();
        assert!(!state.start(&mut backend, desired));
        assert_eq!(
            state.observe(&mut backend).status,
            OwnershipStatus::PartiallyApplied
        );
        assert!(state.stop(&mut backend));
        assert_eq!(backend.values, expected);
    }

    #[test]
    fn repeated_owned_starts_keep_the_original_external_snapshot() {
        let mut backend = Fake::new();
        let original = backend.values.clone();
        let mut state = State::new();
        for desired in [manual(7890), manual(7890), pac(1), pac(1)] {
            assert!(state.start(&mut backend, desired));
        }
        assert!(state.stop(&mut backend));
        assert_eq!(backend.values, original);
    }

    #[test]
    fn partial_second_generation_restores_each_connections_original() {
        let mut backend = Fake::new();
        let originals = backend.values.clone();
        let mut state = State::new();
        assert!(state.start(&mut backend, manual(7890)));
        backend.next(ras(), Write::Reject);
        assert!(!state.start(&mut backend, manual(7891)));
        assert_eq!(backend.values[&None].server, "127.0.0.1:7891");
        assert_eq!(backend.values[&ras()].server, "127.0.0.1:7890");
        assert_eq!(
            state.observe(&mut backend).status,
            OwnershipStatus::PartiallyApplied
        );
        assert!(state.stop(&mut backend));
        assert_eq!(backend.values, originals);
        assert!(!state.has_debt());
        let writes = backend.writes.len();
        assert!(state.stop(&mut backend));
        assert_eq!(backend.writes.len(), writes);
    }

    #[test]
    fn a_manual_write_preserves_untouched_fields_and_keeps_ambiguous_readback() {
        let mut backend = Fake::new();
        backend.next(ras(), Write::ExternalPacBeforeApply);
        let mut state = State::new();
        assert!(!state.start(&mut backend, manual(7890)));
        assert_eq!(
            backend.values[&ras()].pac,
            "https://example.com/external.pac"
        );
        assert_eq!(state.observe(&mut backend).status, OwnershipStatus::Unknown);
        assert!(!state.stop(&mut backend));
        assert_eq!(
            backend.values[&ras()].pac,
            "https://example.com/external.pac"
        );
    }

    #[test]
    fn unread_original_is_never_overwritten() {
        let mut backend = Fake::new();
        backend.failures.insert(ras(), 1);
        let mut state = State::new();
        assert!(!state.start(&mut backend, manual(7890)));
        assert!(backend.writes.iter().all(|(name, _)| name.is_none()));
        assert_eq!(backend.values[&ras()], original(8081));
        assert!(state.stop(&mut backend));
        assert_eq!(backend.values[&None], original(8080));
    }

    #[test]
    fn lost_apply_readback_keeps_a_pending_target_for_stop() {
        let mut backend = Fake::new();
        let originals = backend.values.clone();
        let mut state = State::new();
        assert!(state.start(&mut backend, manual(7890)));
        backend.next(ras(), Write::LoseReadback);
        assert!(!state.start(&mut backend, pac(1)));
        assert_eq!(state.observe(&mut backend).status, OwnershipStatus::Unknown);
        assert!(state.stop(&mut backend));
        assert_eq!(backend.values, originals);
    }

    #[test]
    fn stop_retries_failed_writes_and_lost_readback() {
        for outcome in [Write::Reject, Write::LoseReadback] {
            let mut backend = Fake::new();
            let originals = backend.values.clone();
            let mut state = State::new();
            assert!(state.start(&mut backend, pac(1)));
            backend.next(ras(), outcome);
            assert!(!state.stop(&mut backend));
            assert!(state.has_debt());
            assert!(state.stop(&mut backend));
            assert_eq!(backend.values, originals);
        }
    }

    #[test]
    fn notify_failure_retains_debt_even_after_values_are_restored() {
        let mut backend = Fake::new();
        let mut state = State::new();
        assert!(state.start(&mut backend, pac(1)));
        backend.notify_failures = 1;
        assert!(!state.stop(&mut backend));
        assert!(state.has_debt());
        let writes = backend.writes.len();
        assert!(state.stop(&mut backend));
        assert_eq!(backend.writes.len(), writes);
    }

    #[test]
    fn complete_readback_can_confirm_a_write_that_reported_failure() {
        let mut backend = Fake::new();
        backend.next(ras(), Write::ApplyButFail);
        let mut state = State::new();
        assert!(state.start(&mut backend, manual(7890)));
        assert_eq!(state.observe(&mut backend).status, OwnershipStatus::Owned);
        assert!(state.stop(&mut backend));
    }

    #[test]
    fn ambiguous_partial_write_is_not_claimed_or_overwritten() {
        let mut backend = Fake::new();
        let mut state = State::new();
        assert!(state.start(&mut backend, manual(7890)));
        backend.next(ras(), Write::Partial);
        assert!(!state.start(&mut backend, pac(2)));
        let ambiguous = backend.values[&ras()].clone();
        assert_eq!(state.observe(&mut backend).status, OwnershipStatus::Unknown);
        assert!(!state.stop(&mut backend));
        assert_eq!(backend.values[&ras()], ambiguous);
        assert!(state.has_debt());
    }

    #[test]
    fn external_changes_to_mode_bypass_or_pac_are_not_restored_over() {
        for field in ["flags", "bypass", "pac", "server"] {
            let mut backend = Fake::new();
            let mut state = State::new();
            assert!(state.start(&mut backend, manual(7890)));
            let current = backend.values.get_mut(&ras()).unwrap();
            match field {
                "flags" => current.flags = 1,
                "bypass" => current.bypass = "example.com".into(),
                "pac" => current.pac = "https://example.com/new.pac".into(),
                _ => current.server = "example.com:9090".into(),
            }
            let external = backend.values[&ras()].clone();
            assert!(state.stop(&mut backend));
            assert_eq!(backend.values[&ras()], external);
        }
    }

    #[test]
    fn newly_seen_connections_get_their_own_snapshot_and_removed_names_are_retired() {
        let mut backend = Fake::new();
        let mut state = State::new();
        assert!(state.start(&mut backend, manual(7890)));
        backend.values.remove(&ras());
        assert!(state.start(&mut backend, manual(7891)));
        backend.values.insert(ras(), original(9000));
        assert!(state.start(&mut backend, manual(7892)));
        assert!(state.stop(&mut backend));
        assert_eq!(backend.values[&ras()], original(9000));
        assert_eq!(backend.values[&None], original(8080));
    }

    #[test]
    fn enumeration_failure_cannot_write_or_forget_existing_debt() {
        let mut backend = Fake::new();
        let mut state = State::new();
        assert!(state.start(&mut backend, manual(7890)));
        backend.enumerate_fails = true;
        let writes = backend.writes.len();
        assert!(!state.start(&mut backend, manual(7891)));
        assert!(!state.stop(&mut backend));
        assert_eq!(backend.writes.len(), writes);
        assert!(state.has_debt());
        backend.enumerate_fails = false;
        assert!(state.stop(&mut backend));
    }

    #[test]
    fn pac_guard_compares_the_confirmed_full_target_and_refuses_stale_generation() {
        let mut backend = Fake::new();
        let mut state = State::new();
        assert!(state.start(&mut backend, pac(1)));
        assert_eq!(state.observe(&mut backend).status, OwnershipStatus::Owned);
        backend.values.get_mut(&None).unwrap().pac = "https://example.com/other.pac".into();
        let observed = state.observe(&mut backend);
        assert_eq!(observed.status, OwnershipStatus::Mismatch);
        assert_eq!(observed.mismatch_count, 1);
        assert!(state.refresh(&mut backend, observed.generation));
        assert_eq!(state.observe(&mut backend).status, OwnershipStatus::Owned);
        let writes = backend.writes.len();
        assert!(!state.refresh(&mut backend, observed.generation));
        assert_eq!(backend.writes.len(), writes);
        assert!(state.stop(&mut backend));
        assert_eq!(backend.values[&None].pac, "https://example.com/other.pac");
    }

    #[test]
    fn guard_never_refreshes_unknown_partial_inactive_or_already_owned_state() {
        let mut backend = Fake::new();
        let mut state = State::new();
        assert!(!state.refresh(&mut backend, 0));
        assert!(state.start(&mut backend, pac(1)));
        let observed = state.observe(&mut backend);
        assert!(!state.refresh(&mut backend, observed.generation));
        backend.failures.insert(ras(), 1);
        assert_eq!(state.observe(&mut backend).status, OwnershipStatus::Unknown);
        backend.next(ras(), Write::Reject);
        assert!(!state.start(&mut backend, pac(2)));
        let observed = state.observe(&mut backend);
        let writes = backend.writes.len();
        assert!(!state.refresh(&mut backend, observed.generation));
        assert_eq!(backend.writes.len(), writes);
        assert!(state.stop(&mut backend));
        assert!(!state.refresh(&mut backend, observed.generation));
    }
}
