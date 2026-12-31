//! Extra HTTP headers for servers behind a gate (Cloudflare Access and others).
//!
//! They are secrets, like a token: each one belongs to one origin (scheme, host and port), goes with every request to it
//! (sign-in, pictures, videos, downloads), and never follows a redirection to another one. Given for https, they never
//! travel in clear. The app gives them once, at launch and after each change; they are not saved here.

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

/// Headers of a place, by the way they were given.
#[derive(Default)]
struct Rules {
    /// For an https address.
    encrypted: HeaderMap,
    /// For an http address: also sent once the server has moved to https.
    plain: HeaderMap,
}

static RULES: OnceLock<RwLock<HashMap<String, Rules>>> = OnceLock::new();

fn rules() -> &'static RwLock<HashMap<String, Rules>> {
    RULES.get_or_init(Default::default)
}

/// Place an address leads to: its host, and its port when it is not the usual one of its scheme (a server moves from
/// http to https without becoming another one).
fn place(url: &reqwest::Url) -> Option<String> {
    if !matches!(url.scheme(), "http" | "https" | "ws" | "wss") {
        return None;
    }
    let host = url.host_str()?.to_ascii_lowercase();
    // `port` leaves out the usual one.
    Some(match url.port() {
        Some(port) => format!("{host}:{port}"),
        None => host,
    })
}

fn is_encrypted(url: &reqwest::Url) -> bool {
    matches!(url.scheme(), "https" | "wss")
}

/// "https://Media.example.com:443/jellyfin/" → "https://media.example.com": what the headers of an address belong to.
/// None if it is not the address of a server.
#[uniffi::export]
pub fn server_origin(address: &str) -> Option<String> {
    let address = address.trim();
    // As elsewhere in the app: http when nothing is said.
    let url = if address.contains("://") {
        reqwest::Url::parse(address)
    } else {
        reqwest::Url::parse(&format!("http://{address}"))
    }
    .ok()?;
    let scheme = if is_encrypted(&url) { "https" } else { "http" };
    place(&url).map(|place| format!("{scheme}://{place}"))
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
    // At its end, a backslash would hide the separator of the next one from the player (see `as_player_fields`).
    if value.is_empty()
        || !value.bytes().all(|b| (0x20..0x7f).contains(&b))
        || value.ends_with('\\')
    {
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
    let mut fresh: HashMap<String, Rules> = HashMap::new();
    for entry in all {
        let address = crate::profiles::normalize_server_url(&entry.address);
        let Ok(url) = reqwest::Url::parse(&address) else {
            continue;
        };
        let Some(place) = place(&url) else { continue };
        let rules = fresh.entry(place).or_default();
        let map = if is_encrypted(&url) {
            &mut rules.encrypted
        } else {
            &mut rules.plain
        };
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
    let mut table = rules().write().unwrap_or_else(|e| e.into_inner());
    // A place whose headers were removed keeps an empty entry: a request made just before may still carry them.
    for place in table.keys() {
        fresh.entry(place.clone()).or_default();
    }
    *table = fresh;
}

/// Headers to send with a request to this address.
pub(crate) fn for_url(url: &str) -> HeaderMap {
    let Ok(url) = reqwest::Url::parse(url) else {
        return HeaderMap::new();
    };
    let Some(place) = place(&url) else {
        return HeaderMap::new();
    };
    let table = rules().read().unwrap_or_else(|e| e.into_inner());
    let Some(rules) = table.get(&place) else {
        return HeaderMap::new();
    };
    let mut headers = rules.plain.clone();
    if is_encrypted(&url) {
        for (name, value) in &rules.encrypted {
            headers.insert(name.clone(), value.clone());
        }
    }
    headers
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

/// As mpv wants them in `http-header-fields`: separated by commas, those inside a value being escaped. It does not
/// unescape anything else.
pub(crate) fn as_player_fields(url: &str) -> String {
    server_headers(url)
        .iter()
        .map(|h| {
            let value = h.value.replace(',', "\\,");
            format!(",{}: {value}", h.name)
        })
        .collect()
}

/// Has this place been given headers since the launch of the app?
fn has_had_secrets(url: &reqwest::Url) -> bool {
    let table = rules().read().unwrap_or_else(|e| e.into_inner());
    place(url).is_some_and(|place| table.contains_key(&place))
}

/// Which redirections are followed to another place, or to one that is not encrypted.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Redirections {
    /// None: for the questions asked of the server. What another one answers (the sign-in page of a gate or of a hotel
    /// Wi-Fi) is not an answer, and would pass for a success.
    SameServer,
    /// Those of a server without secret headers: some keep their files elsewhere.
    Files,
}

pub(crate) fn redirect_policy(allowed: Redirections) -> reqwest::redirect::Policy {
    reqwest::redirect::Policy::custom(move |attempt| {
        let leaves = attempt.previous().last().is_some_and(|from| {
            let same = place(from) == place(attempt.url());
            let loses_encryption = from.scheme() == "https" && attempt.url().scheme() == "http";
            (!same || loses_encryption)
                && (allowed == Redirections::SameServer || has_had_secrets(from))
        });
        if attempt.previous().len() > 10 {
            attempt.error("too many redirections")
        } else if leaves {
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
            ("X-Test", "ends with\\"),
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
        rules_for("", "https://Headers.example.com/jellyfin");
        for same in [
            "https://headers.example.com/Items/1",
            "https://headers.example.com:443/x",
            "wss://headers.example.com/socket",
        ] {
            assert_eq!(server_headers(same).len(), 1, "{same}");
        }
        for other in [
            "http://headers.example.com/x", // in clear
            "ws://headers.example.com/socket",
            "https://headers.example.com:80/x",
            "https://example.com/x",
            "https://headers.example.com.evil.example.org/x",
            "https://headers.example.com:8920/x",
            "file:///tmp/x",
            "not an address",
        ] {
            assert!(server_headers(other).is_empty(), "{other}");
        }
        // Given for http: a server that moves to https is still the same.
        rules_for("", "http://plain.example.com");
        assert_eq!(server_headers("http://plain.example.com/x").len(), 1);
        assert_eq!(server_headers("https://plain.example.com/x").len(), 1);
    }

    #[test]
    fn an_origin_is_written_in_one_way() {
        for address in [
            "https://media.example.com",
            " https://Media.Example.com:443/jellyfin/ ",
            "https://media.example.com/seerr",
        ] {
            assert_eq!(
                server_origin(address).as_deref(),
                Some("https://media.example.com"),
                "{address}"
            );
        }
        assert_eq!(
            server_origin("nas.example.com:8096").as_deref(),
            Some("http://nas.example.com:8096")
        );
        for none in ["", "  ", "https://", "http://"] {
            assert_eq!(server_origin(none), None, "{none}");
        }
    }

    fn rules_for(url: &str, address: &str) -> Vec<ServerHeader> {
        set_server_headers(vec![ServerHeaders {
            address: address.into(),
            headers: vec![header("x-gate", "secret, with\\comma")],
        }]);
        server_headers(url)
    }

    #[test]
    fn the_player_gets_them_in_its_own_form() {
        let _table = TABLE_IN_USE.blocking_lock();
        rules_for("", "https://player.example.com");
        assert_eq!(
            as_player_fields("https://player.example.com/v"),
            ",x-gate: secret\\, with\\comma"
        );
        assert_eq!(as_player_fields("https://elsewhere.example.com/v"), "");
    }
}
