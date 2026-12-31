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
