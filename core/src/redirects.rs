//! Which redirections of the server are followed.

/// Place an address leads to: its host, and its port when it is not the usual one of its scheme (a server moves from
/// http to https without becoming another one).
fn place(url: &reqwest::Url) -> Option<(String, Option<u16>)> {
    Some((url.host_str()?.to_ascii_lowercase(), url.port()))
}

/// For the questions asked of the server: never to another one, nor in clear after https. What another one answers (the
/// sign-in page of a hotel Wi-Fi) is not an answer, and would pass for a success.
pub(crate) fn same_server() -> reqwest::redirect::Policy {
    reqwest::redirect::Policy::custom(|attempt| {
        let leaves = attempt.previous().last().is_some_and(|from| {
            let loses_encryption = from.scheme() == "https" && attempt.url().scheme() == "http";
            place(from) != place(attempt.url()) || loses_encryption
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

/// The same host and port, no longer encrypted: the HTTP client removes the token for another place, not for this one.
fn shows_the_token(from: &reqwest::Url, to: &reqwest::Url) -> bool {
    from.scheme() == "https"
        && to.scheme() == "http"
        && from.host_str() == to.host_str()
        && from.port_or_known_default() == to.port_or_known_default()
}

/// For the files: some servers keep them elsewhere.
pub(crate) fn files() -> reqwest::redirect::Policy {
    reqwest::redirect::Policy::custom(|attempt| {
        let shows_the_token = attempt
            .previous()
            .last()
            .is_some_and(|from| shows_the_token(from, attempt.url()));
        if attempt.previous().len() > 10 {
            attempt.error("too many redirections")
        } else if shows_the_token {
            attempt.stop()
        } else {
            attempt.follow()
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_token_is_never_shown_in_clear() {
        let shows =
            |from: &str, to: &str| shows_the_token(&from.parse().unwrap(), &to.parse().unwrap());
        assert!(shows(
            "https://media.example.com:8920/a",
            "http://media.example.com:8920/a"
        ));
        // Other ports or hosts: the client removes the token by itself.
        assert!(!shows(
            "https://media.example.com/a",
            "http://media.example.com/a"
        ));
        assert!(!shows(
            "https://media.example.com/a",
            "http://files.example.com/a"
        ));
        assert!(!shows(
            "http://media.example.com:8096/a",
            "http://media.example.com:8096/b"
        ));
    }
}
