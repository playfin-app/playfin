//! Extra HTTP headers for servers behind a gate (Cloudflare Access and others).
//!
//! They are secrets, like a token: each one belongs to one address, goes with every request to it (sign-in, pictures,
//! videos, downloads), and never follows a redirection to another one. The app gives them once, at launch and after
//! each change; they are not saved here.

use crate::JellyfinError;
use reqwest::header::{HeaderMap, HeaderName, HeaderValue};
use std::collections::HashMap;
use std::sync::{OnceLock, RwLock};

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ServerHeader {
    pub name: String,
    pub value: String,
}

/// Headers of an address ("https://jellyfin.example.com").
#[derive(Clone, uniffi::Record)]
pub struct ServerHeaders {
    pub address: String,
    pub headers: Vec<ServerHeader>,
}

static RULES: OnceLock<RwLock<HashMap<String, HeaderMap>>> = OnceLock::new();

fn rules() -> &'static RwLock<HashMap<String, HeaderMap>> {
    RULES.get_or_init(Default::default)
}

/// Place an address leads to: its host, and its port when it is not one of the usual two (a server moves from http to
/// https without becoming another one).
fn place(url: &reqwest::Url) -> Option<String> {
    let host = url.host_str()?.to_ascii_lowercase();
    Some(match url.port() {
        Some(port) if port != 80 && port != 443 => format!("{host}:{port}"),
        _ => host,
    })
}

/// Names that the app fills in itself, or that would break the request.
const RESERVED: &[&str] = &[
    "authorization",
    "connection",
    "content-encoding",
    "content-length",
    "content-type",
    "host",
    "range",
    "transfer-encoding",
    "upgrade",
];

/// Can this header be sent? The message says why not.
#[uniffi::export]
pub fn check_server_header(header: ServerHeader) -> Result<ServerHeader, JellyfinError> {
    let refuse = |why: &str| Err(JellyfinError::InvalidInput(why.to_string()));
    let (name, value) = (header.name.trim(), header.value.trim());
    if name.is_empty() || HeaderName::from_bytes(name.as_bytes()).is_err() {
        return refuse("header name");
    }
    if RESERVED.contains(&name.to_ascii_lowercase().as_str()) {
        return refuse("reserved header");
    }
    if value.is_empty() || !value.bytes().all(|b| (0x20..0x7f).contains(&b)) {
        return refuse("header value");
    }
    Ok(ServerHeader {
        name: name.to_string(),
        value: value.to_string(),
    })
}

/// Replaces all the headers. Those that cannot be sent are left out.
#[uniffi::export]
pub fn set_server_headers(all: Vec<ServerHeaders>) {
    let mut fresh: HashMap<String, HeaderMap> = HashMap::new();
    for entry in all {
        let address = crate::profiles::normalize_server_url(&entry.address);
        let Some(place) = reqwest::Url::parse(&address).ok().as_ref().and_then(place) else {
            continue;
        };
        let map = fresh.entry(place).or_default();
        for header in entry.headers {
            let Ok(header) = check_server_header(header) else {
                continue;
            };
            if let (Ok(name), Ok(mut value)) = (
                HeaderName::from_bytes(header.name.as_bytes()),
                HeaderValue::from_str(&header.value),
            ) {
                value.set_sensitive(true); // hidden in the logs of the HTTP client
                map.insert(name, value);
            }
        }
    }
    fresh.retain(|_, map| !map.is_empty());
    *rules().write().unwrap_or_else(|e| e.into_inner()) = fresh;
}

/// Headers to send with a request to this address.
pub(crate) fn for_url(url: &str) -> HeaderMap {
    let Some(place) = reqwest::Url::parse(url).ok().as_ref().and_then(place) else {
        return HeaderMap::new();
    };
    rules()
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .get(&place)
        .cloned()
        .unwrap_or_default()
}

/// The same for the requests that the app makes itself (pictures, player, web socket).
#[uniffi::export]
pub fn server_headers(url: &str) -> Vec<ServerHeader> {
    for_url(url)
        .iter()
        .filter_map(|(name, value)| {
            Some(ServerHeader {
                name: name.to_string(),
                value: value.to_str().ok()?.to_string(),
            })
        })
        .collect()
}

/// As mpv wants them in `http-header-fields`: separated by commas, those inside a value being escaped.
pub(crate) fn as_player_fields(url: &str) -> String {
    server_headers(url)
        .iter()
        .map(|h| {
            let value = h.value.replace('\\', "\\\\").replace(',', "\\,");
            format!(",{}: {value}", h.name)
        })
        .collect()
}

/// Redirections: as usual, except from an address with secrets to another place, or to one that is not encrypted.
pub(crate) fn redirect_policy() -> reqwest::redirect::Policy {
    reqwest::redirect::Policy::custom(|attempt| {
        let leaves = attempt.previous().last().is_some_and(|from| {
            let has_secrets = !for_url(from.as_str()).is_empty();
            let same = place(from) == place(attempt.url());
            let loses_encryption = from.scheme() == "https" && attempt.url().scheme() == "http";
            has_secrets && (!same || loses_encryption)
        });
        if leaves || attempt.previous().len() > 10 {
            attempt.stop()
        } else {
            attempt.follow()
        }
    })
}

/// The table is shared by the whole program: the tests that write in it wait for one another.
#[cfg(test)]
pub(crate) static TABLE_IN_USE: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

#[cfg(test)]
mod tests {
    use super::*;

    fn header(name: &str, value: &str) -> ServerHeader {
        ServerHeader {
            name: name.into(),
            value: value.into(),
        }
    }

    #[test]
    fn only_headers_that_can_be_sent() {
        let ok = check_server_header(header(" CF-Access-Client-Id ", " abc.access ")).unwrap();
        assert_eq!(
            (ok.name.as_str(), ok.value.as_str()),
            ("CF-Access-Client-Id", "abc.access")
        );
        for (name, value) in [
            ("", "x"),
            ("two words", "x"),
            ("Name:", "x"),
            ("X-Test", ""),
            ("X-Test", "a\r\nHost: evil.example.com"),
            ("Authorization", "Basic x"),
            ("HOST", "evil.example.com"),
        ] {
            assert!(
                check_server_header(header(name, value)).is_err(),
                "{name}: {value}"
            );
        }
    }

    #[test]
    fn a_header_belongs_to_one_place() {
        let _table = TABLE_IN_USE.blocking_lock();
        let read = |url: &str| rules_for(url, "https://Headers.example.com/jellyfin");
        assert_eq!(read("https://headers.example.com/Items/1").len(), 1);
        assert_eq!(
            read("http://headers.example.com:80/x").len(),
            1,
            "the same server"
        );
        for other in [
            "https://example.com/x",
            "https://headers.example.com.evil.example.org/x",
            "https://headers.example.com:8920/x",
            "file:///tmp/x",
            "not an address",
        ] {
            assert!(read(other).is_empty(), "{other}");
        }
    }

    fn rules_for(url: &str, address: &str) -> Vec<ServerHeader> {
        let normalized = crate::profiles::normalize_server_url(address);
        let place = place(&reqwest::Url::parse(&normalized).unwrap()).unwrap();
        let mut map = HeaderMap::new();
        map.insert("x-gate", HeaderValue::from_static("secret, with\\comma"));
        rules().write().unwrap().insert(place, map);
        server_headers(url)
    }

    #[test]
    fn the_player_gets_them_in_its_own_form() {
        let _table = TABLE_IN_USE.blocking_lock();
        rules_for("", "https://player.example.com");
        assert_eq!(
            as_player_fields("https://player.example.com/v"),
            ",x-gate: secret\\, with\\\\comma"
        );
        assert_eq!(as_player_fields("https://elsewhere.example.com/v"), "");
    }
}
