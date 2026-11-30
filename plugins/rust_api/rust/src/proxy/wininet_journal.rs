//! vps2vpn: the system proxy settings from before a connect, kept on disk.
//!
//! `State` holds them in memory, which a crash or a killed process loses:
//! the next start could only clear the dead local proxy, not bring back the
//! company proxy or PAC that was there before. Each connection's original
//! and the target written over it are saved before the first write and
//! dropped once restored; the next start restores a connection only while it
//! still shows exactly that target and nothing listens behind it.

use super::wininet_state::{Backend, Settings, WriteFields};

type Connection = Option<String>;

const HEADER: &str = "vps2vpn-proxy-restore v1";

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Saved {
    pub connection: Connection,
    pub original: Settings,
    pub target: Settings,
}

fn hex(value: &str) -> String {
    value.bytes().map(|b| format!("{b:02x}")).collect()
}

fn unhex(value: &str) -> Option<String> {
    if value.len() % 2 != 0 {
        return None;
    }
    let bytes = (0..value.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(value.get(i..i + 2)?, 16).ok())
        .collect::<Option<Vec<u8>>>()?;
    String::from_utf8(bytes).ok()
}

fn settings_fields(s: &Settings) -> String {
    format!("{}\t{}\t{}\t{}", s.flags, hex(&s.server), hex(&s.bypass), hex(&s.pac))
}

fn parse_settings(fields: &[&str]) -> Option<Settings> {
    Some(Settings {
        flags: fields.first()?.parse().ok()?,
        server: unhex(fields.get(1)?)?,
        bypass: unhex(fields.get(2)?)?,
        pac: unhex(fields.get(3)?)?,
    })
}

pub(crate) fn encode(saved: &[Saved]) -> String {
    let mut out = String::from(HEADER);
    for item in saved {
        let name = item.connection.as_deref().map_or_else(|| "-".to_string(), hex);
        out.push_str(&format!(
            "\n{name}\t{}\t{}",
            settings_fields(&item.original),
            settings_fields(&item.target)
        ));
    }
    out.push('\n');
    out
}

/// None for a file from another version or a damaged one: then nothing is
/// restored from it, and the usual stale-proxy sweep still runs.
pub(crate) fn decode(text: &str) -> Option<Vec<Saved>> {
    let mut lines = text.lines();
    if lines.next()? != HEADER {
        return None;
    }
    lines
        .filter(|line| !line.is_empty())
        .map(|line| {
            let fields: Vec<&str> = line.split('\t').collect();
            if fields.len() != 9 {
                return None;
            }
            let connection = match fields[0] {
                "-" => None,
                name => Some(unhex(name)?),
            };
            Some(Saved {
                connection,
                original: parse_settings(&fields[1..5])?,
                target: parse_settings(&fields[5..9])?,
            })
        })
        .collect()
}

/// Puts back each saved connection that still shows our target and whose
/// local proxy nothing serves any more (`released`). One changed since by
/// the user or another program is left alone. False while a connection
/// could not be read or written, so the record is kept for the next try.
pub(crate) fn recover(
    saved: &[Saved],
    backend: &mut impl Backend,
    mut released: impl FnMut(&Settings) -> bool,
) -> bool {
    let mut done = true;
    let mut wrote = false;
    for item in saved {
        let Some(current) = backend.read(&item.connection) else {
            done = false;
            continue;
        };
        if current != item.target || !released(&item.target) {
            continue;
        }
        let restored = backend.restoration(&item.original);
        backend.write(&item.connection, &restored, WriteFields::All);
        wrote = true;
        if backend.read(&item.connection).as_ref() != Some(&restored) {
            done = false;
        }
    }
    if wrote && !backend.notify() {
        done = false;
    }
    done
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    fn settings(flags: u32, server: &str, pac: &str) -> Settings {
        Settings {
            flags,
            server: server.into(),
            bypass: "<local>;intra.example".into(),
            pac: pac.into(),
        }
    }

    fn company() -> Settings {
        settings(3, "proxy.example:3128", "http://wpad.example/proxy.pac")
    }

    fn ours() -> Settings {
        settings(3, "127.0.0.1:7890", "http://wpad.example/proxy.pac")
    }

    struct Fake {
        values: BTreeMap<Connection, Settings>,
        unreadable: bool,
        writes: usize,
    }

    impl Backend for Fake {
        fn connections(&mut self) -> Option<Vec<Connection>> {
            Some(self.values.keys().cloned().collect())
        }
        fn read(&mut self, name: &Connection) -> Option<Settings> {
            (!self.unreadable).then(|| self.values.get(name).cloned()).flatten()
        }
        fn write(&mut self, name: &Connection, value: &Settings, _: WriteFields) -> bool {
            self.writes += 1;
            self.values.insert(name.clone(), value.clone());
            true
        }
        fn notify(&mut self) -> bool {
            true
        }
        fn restoration(&mut self, value: &Settings) -> Settings {
            value.clone()
        }
    }

    fn saved() -> Vec<Saved> {
        vec![
            Saved { connection: None, original: company(), target: ours() },
            Saved {
                connection: Some("VPN \u{4e2d}\t1".into()),
                original: settings(1, "", ""),
                target: settings(3, "127.0.0.1:7890", ""),
            },
        ]
    }

    #[test]
    fn round_trips_any_name_and_refuses_damage() {
        let text = encode(&saved());
        assert_eq!(decode(&text), Some(saved()));
        assert_eq!(decode(&encode(&[])), Some(vec![]));
        assert_eq!(decode(""), None);
        assert_eq!(decode("vps2vpn-proxy-restore v2\n"), None);
        assert_eq!(decode(&text.replace("\t3\t", "\tx\t")), None);
        assert_eq!(decode(&text[..text.len() - 4]), None);
    }

    #[test]
    fn a_killed_session_gets_the_company_proxy_back() {
        let mut fake = Fake {
            values: BTreeMap::from([(None, ours())]),
            unreadable: false,
            writes: 0,
        };
        assert!(recover(&saved()[..1], &mut fake, |_| true));
        assert_eq!(fake.values[&None], company());
    }

    #[test]
    fn a_setting_changed_since_or_still_served_is_left_alone() {
        let changed = settings(3, "other.example:8080", "");
        let mut fake = Fake {
            values: BTreeMap::from([(None, changed.clone())]),
            unreadable: false,
            writes: 0,
        };
        assert!(recover(&saved()[..1], &mut fake, |_| true));
        assert_eq!(fake.values[&None], changed);
        fake.values.insert(None, ours());
        assert!(recover(&saved()[..1], &mut fake, |_| false)); // another instance serves it
        assert_eq!(fake.values[&None], ours());
        assert_eq!(fake.writes, 0);
    }

    #[test]
    fn an_unreadable_connection_keeps_the_record() {
        let mut fake = Fake {
            values: BTreeMap::from([(None, ours())]),
            unreadable: true,
            writes: 0,
        };
        assert!(!recover(&saved()[..1], &mut fake, |_| true));
    }
}
