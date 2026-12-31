//! Errors returned to Swift.

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum JellyfinError {
    #[error("network error: {0}")]
    Network(String),
    #[error("server unreachable: {0}")]
    ServerUnreachable(String),
    #[error("you must sign in first")]
    NotLoggedIn,
    #[error("incorrect credentials or expired session")]
    Unauthorized,
    #[error("access denied: {0}")]
    Forbidden(String),
    #[error("server error ({code}): {message}")]
    ServerError { code: u16, message: String },
    #[error("resource not found: {0}")]
    NotFound(String),
    #[error("unsupported server version ({0}, minimum required: 10.9)")]
    UnsupportedServerVersion(String),
    #[error("data decoding error: {0}")]
    Decode(String),
    #[error("cache error: {0}")]
    Cache(String),
    #[error("invalid parameter: {0}")]
    InvalidInput(String),
    #[error("the server identifier does not match the expected server: {0}")]
    ServerMismatch(String),
    #[error("storage error: {0}")]
    Storage(String),
}

impl JellyfinError {
    /// Error of an HTTP answer that is not a success. The server did answer: never a network failure, which would
    /// switch the app to offline mode (pitfalls 1 and 21).
    pub(crate) fn from_status(status: reqwest::StatusCode, detail: String) -> Self {
        match status.as_u16() {
            401 => Self::Unauthorized,
            403 => Self::Forbidden(detail),
            404 => Self::NotFound(detail),
            code => Self::ServerError {
                code,
                message: status.to_string(),
            },
        }
    }

    /// A refusal that asking again will not change, unlike a busy server (408, 429, 5xx) or a lost network.
    pub(crate) fn is_definitive_refusal(&self) -> bool {
        match self {
            Self::NotFound(_) | Self::Forbidden(_) => true,
            Self::ServerError { code, .. } => {
                // 3xx: a redirection that was not followed (see `server_headers::redirect_policy`).
                (300..500).contains(code) && !matches!(code, 408 | 429)
            }
            _ => false,
        }
    }
}

impl From<reqwest::Error> for JellyfinError {
    fn from(err: reqwest::Error) -> Self {
        if err.is_timeout() || err.is_connect() {
            Self::ServerUnreachable(err.to_string())
        } else if let Some(status) = err.status() {
            Self::from_status(status, err.to_string())
        } else if is_unreadable_answer(&err) {
            Self::Decode(err.to_string())
        } else {
            Self::Network(err.to_string())
        }
    }
}

/// Complete answer that is not the expected JSON (the page of a proxy or of a hotel Wi-Fi). reqwest also reports a
/// connection lost in the middle of an answer as a "decode" error: that one is a network failure.
fn is_unreadable_answer(err: &reqwest::Error) -> bool {
    err.is_decode()
        && std::error::Error::source(err).is_some_and(|source| source.is::<serde_json::Error>())
}
