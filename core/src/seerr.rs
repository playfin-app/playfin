//! Asking for a film or a series that the library does not have, through the user's own request server (Seerr, formerly
//! Jellyseerr and Overseerr). Nothing else is contacted: the posters come through it too.

use crate::JellyfinError;
use reqwest::header::{COOKIE, HeaderValue};
use serde::{Deserialize, Serialize};
use std::sync::Mutex;
use std::time::Duration;

/// Where a title stands on the request server.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RequestStatus {
    /// Can be asked for.
    None,
    /// Waiting for the administrator.
    Pending,
    /// Accepted, being fetched.
    Processing,
    /// A series with some of its seasons.
    PartlyAvailable,
    Available,
    /// The administrator does not want it.
    Refused,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, uniffi::Enum)]
#[serde(rename_all = "lowercase")]
pub enum RequestKind {
    Movie,
    Tv,
}

/// A film or a series found by the request server.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct RequestableTitle {
    pub id: i64,
    pub kind: RequestKind,
    pub title: String,
    pub year: Option<i32>,
    pub overview: String,
    pub poster_url: Option<String>,
    pub status: RequestStatus,
}

/// Code to approve with the Jellyfin account, and the secret to finish the sign-in with.
#[derive(Debug, Clone, uniffi::Record)]
pub struct RequestSignIn {
    pub code: String,
    pub secret: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SearchResult {
    id: i64,
    #[serde(default)]
    media_type: String,
    title: Option<String>,
    name: Option<String>,
    release_date: Option<String>,
    first_air_date: Option<String>,
    #[serde(default)]
    overview: Option<String>,
    poster_path: Option<String>,
    media_info: Option<MediaInfo>,
}

#[derive(Deserialize)]
struct MediaInfo {
    status: Option<i32>,
}

fn status_of(info: Option<&MediaInfo>) -> RequestStatus {
    match info.and_then(|i| i.status) {
        Some(2) => RequestStatus::Pending,
        Some(3) => RequestStatus::Processing,
        Some(4) => RequestStatus::PartlyAvailable,
        Some(5) => RequestStatus::Available,
        Some(6) => RequestStatus::Refused,
        // 1: known but never asked for. 7: deleted since, it can be asked for again.
        _ => RequestStatus::None,
    }
}

/// Client of a request server. The session is a cookie, saved by the app like the Jellyfin token.
#[derive(uniffi::Object)]
pub struct RequestClient {
    http: Result<reqwest::Client, String>,
    base: String,
    cookie: Mutex<Option<String>>,
}

/// "http://nas.example.com:5055/" → "http://nas.example.com:5055". Without a scheme: http, as typed in a browser on a home network.
fn clean_address(address: &str) -> Result<String, JellyfinError> {
    let invalid = || JellyfinError::InvalidInput("address of the request server".into());
    let address = address.trim();
    let full = if address.contains("://") {
        address.to_string()
    } else {
        format!("http://{address}")
    };
    let url = reqwest::Url::parse(&full).map_err(|_| invalid())?;
    if !matches!(url.scheme(), "http" | "https") || url.host_str().is_none_or(str::is_empty) {
        return Err(invalid());
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err(invalid());
    }
    // Copied from a browser: "https://ask.example.com/?tab=movies#top".
    let mut url = url;
    url.set_query(None);
    url.set_fragment(None);
    Ok(url.as_str().trim_end_matches('/').to_string())
}

#[uniffi::export(async_runtime = "tokio")]
impl RequestClient {
    /// `session`: the one saved after a sign-in (see `session`).
    #[uniffi::constructor]
    pub fn new(address: String, session: Option<String>) -> Result<Self, JellyfinError> {
        Ok(Self {
            http: reqwest::Client::builder()
                .connect_timeout(Duration::from_secs(5))
                .timeout(Duration::from_secs(20))
                // The cookie goes with every request: never to another server.
                .redirect(reqwest::redirect::Policy::none())
                .build()
                .map_err(|e| e.to_string()),
            base: clean_address(&address)?,
            cookie: Mutex::new(session.filter(|s| !s.is_empty())),
        })
    }

    pub fn address(&self) -> String {
        self.base.clone()
    }

    /// Session to save. It gives access to the account: kept like a password.
    pub fn session(&self) -> Option<String> {
        self.cookie
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    /// Is this really a request server, reachable?
    pub async fn check(&self) -> Result<(), JellyfinError> {
        #[derive(Deserialize)]
        struct Status {
            version: String,
        }
        let status: Status = self
            .send(self.http()?.get(self.url("/status")))
            .await?
            .json()
            .await?;
        if status.version.is_empty() {
            return Err(JellyfinError::Decode("no version".into()));
        }
        Ok(())
    }

    /// Starts a sign-in without a password: the code is to be approved by the Jellyfin account.
    pub async fn begin_sign_in(&self) -> Result<RequestSignIn, JellyfinError> {
        #[derive(Deserialize)]
        struct Started {
            code: String,
            secret: String,
        }
        let url = self.url("/auth/jellyfin/quickconnect/initiate");
        let started: Started = self.send(self.http()?.post(url)).await?.json().await?;
        Ok(RequestSignIn {
            code: started.code,
            secret: started.secret,
        })
    }

    /// Ends the sign-in once the code is approved.
    pub async fn finish_sign_in(&self, secret: String) -> Result<(), JellyfinError> {
        let url = self.url("/auth/jellyfin/quickconnect/authenticate");
        let body = serde_json::json!({ "secret": secret });
        self.sign_in(self.http()?.post(url).json(&body)).await
    }

    /// For a request server too old for the code, or a Jellyfin server that does not allow it.
    pub async fn sign_in_with_password(
        &self,
        username: String,
        password: String,
    ) -> Result<(), JellyfinError> {
        let body = serde_json::json!({ "username": username, "password": password });
        let request = self.http()?.post(self.url("/auth/jellyfin")).json(&body);
        self.sign_in(request).await
    }

    /// Is the saved session still valid?
    pub async fn is_signed_in(&self) -> Result<bool, JellyfinError> {
        if self.session().is_none() {
            return Ok(false);
        }
        match self.send(self.http()?.get(self.url("/auth/me"))).await {
            Ok(_) => Ok(true),
            Err(JellyfinError::Unauthorized | JellyfinError::Forbidden(_)) => Ok(false),
            Err(other) => Err(other),
        }
    }

    /// Ends the session on the server. The app forgets it whatever the answer.
    pub async fn sign_out(&self) {
        if let Ok(http) = self.http() {
            let _ = self.send(http.post(self.url("/auth/logout"))).await;
        }
        *self.cookie.lock().unwrap_or_else(|e| e.into_inner()) = None;
    }

    /// Films and series matching a text, whether the library has them or not. `language`: of the titles ("fr").
    /// Does this server hand out the posters itself? Off at first ("Enable Image Caching", in its settings): its own pages
    /// then take them from another website, which the app does not do.
    pub async fn gives_posters(&self) -> bool {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Settings {
            cache_images: Option<bool>,
        }
        let settings = async {
            let request = self.http()?.get(self.url("/settings/public"));
            Ok::<Settings, JellyfinError>(self.send(request).await?.json().await?)
        };
        // Not known: nothing is said.
        settings
            .await
            .map_or(true, |s| s.cache_images.unwrap_or(true))
    }

    pub async fn search(
        &self,
        text: String,
        language: String,
    ) -> Result<Vec<RequestableTitle>, JellyfinError> {
        #[derive(Deserialize)]
        struct Page {
            #[serde(default)]
            results: Vec<SearchResult>,
        }
        let text = text.trim();
        if text.is_empty() {
            return Ok(Vec::new());
        }
        // This server refuses the "+" that usually stands for a space.
        let mut url = reqwest::Url::parse(&self.url("/search"))
            .map_err(|_| JellyfinError::InvalidInput("address of the request server".into()))?;
        let encoded = |value: &str| {
            value
                .bytes()
                .map(|b| match b {
                    b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                        (b as char).to_string()
                    }
                    other => format!("%{other:02X}"),
                })
                .collect::<String>()
        };
        url.set_query(Some(&format!(
            "query={}&page=1&language={}",
            encoded(text),
            encoded(&language)
        )));
        let page: Page = self.send(self.http()?.get(url)).await?.json().await?;
        Ok(page
            .results
            .into_iter()
            .filter_map(|r| self.title(r))
            .collect())
    }

    /// Asks for a film, or for every season of a series. Returns where it stands now.
    pub async fn request(
        &self,
        id: i64,
        kind: RequestKind,
    ) -> Result<RequestStatus, JellyfinError> {
        #[derive(Deserialize)]
        struct Created {
            media: Option<MediaInfo>,
        }
        let mut body = serde_json::json!({ "mediaType": kind, "mediaId": id });
        if kind == RequestKind::Tv {
            body["seasons"] = "all".into();
        }
        let request = self.http()?.post(self.url("/request")).json(&body);
        let created: Created = self.send(request).await?.json().await?;
        Ok(match status_of(created.media.as_ref()) {
            RequestStatus::None => RequestStatus::Pending,
            status => status,
        })
    }
}

impl RequestClient {
    fn http(&self) -> Result<&reqwest::Client, JellyfinError> {
        self.http
            .as_ref()
            .map_err(|e| JellyfinError::Network(format!("HTTP client unavailable: {e}")))
    }

    fn url(&self, path: &str) -> String {
        format!("{}/api/v1{path}", self.base)
    }

    fn title(&self, result: SearchResult) -> Option<RequestableTitle> {
        let kind = match result.media_type.as_str() {
            "movie" => RequestKind::Movie,
            "tv" => RequestKind::Tv,
            // People and collections cannot be asked for.
            _ => return None,
        };
        let date = result.release_date.or(result.first_air_date);
        Some(RequestableTitle {
            id: result.id,
            kind,
            title: result.title.or(result.name).filter(|t| !t.is_empty())?,
            year: date.and_then(|d| d.get(..4)?.parse().ok()),
            overview: result.overview.unwrap_or_default(),
            // Its picture proxy, when the administrator has turned it on. Never the website the picture comes from.
            poster_url: result
                .poster_path
                .filter(|p| p.starts_with('/') && !p.contains(".."))
                .map(|p| format!("{}/imageproxy/tmdb/t/p/w300_and_h450_face{p}", self.base)),
            status: status_of(result.media_info.as_ref()),
        })
    }

    async fn sign_in(&self, request: reqwest::RequestBuilder) -> Result<(), JellyfinError> {
        let response = self.send(request).await?;
        let cookie = response
            .headers()
            .get_all(reqwest::header::SET_COOKIE)
            .iter()
            .filter_map(|value| value.to_str().ok())
            .filter_map(|value| value.split(';').next())
            .find(|pair| pair.starts_with("connect.sid=") && pair.len() > "connect.sid=".len())
            .map(str::to_string)
            .ok_or_else(|| JellyfinError::Decode("no session in the answer".into()))?;
        *self.cookie.lock().unwrap_or_else(|e| e.into_inner()) = Some(cookie);
        Ok(())
    }

    async fn send(
        &self,
        request: reqwest::RequestBuilder,
    ) -> Result<reqwest::Response, JellyfinError> {
        let mut headers = crate::server_headers::for_url(&self.base);
        // The gate in front of the server can have its own cookie: one header for both.
        let cookies: Vec<String> = headers
            .get(COOKIE)
            .and_then(|value| value.to_str().ok().map(str::to_string))
            .into_iter()
            .chain(self.session())
            .collect();
        if !cookies.is_empty() {
            let mut value = HeaderValue::from_str(&cookies.join("; "))
                .map_err(|_| JellyfinError::InvalidInput("session".into()))?;
            value.set_sensitive(true);
            headers.insert(COOKIE, value);
        }
        let response = request.headers(headers).send().await?;
        let status = response.status();
        if status.is_redirection() {
            return Err(JellyfinError::InvalidInput(
                "the request server answers with another address".into(),
            ));
        }
        if !status.is_success() {
            let path = response.url().path().to_string();
            return Err(JellyfinError::from_status(status, path));
        }
        Ok(response)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use wiremock::matchers::{body_json, header, method, path};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    #[test]
    fn addresses_are_cleaned() {
        let ok = |a: &str| clean_address(a).unwrap();
        assert_eq!(ok(" nas.example.com:5055/ "), "http://nas.example.com:5055");
        assert_eq!(ok("https://ask.example.com"), "https://ask.example.com");
        assert_eq!(
            ok("https://example.com/seerr/"),
            "https://example.com/seerr"
        );
        assert_eq!(
            ok("HTTPS://Ask.example.com/seerr/?tab=movies#top"),
            "https://ask.example.com/seerr"
        );
        for bad in ["", "ftp://example.com", "http://", "javascript://x"] {
            assert!(clean_address(bad).is_err(), "{bad}");
        }
        let with_a_name = format!("https://{}@example.com", "user:password");
        assert!(clean_address(&with_a_name).is_err());
    }

    /// The code is approved by the Jellyfin account, then every request carries the session.
    #[tokio::test]
    async fn a_sign_in_without_a_password() {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/api/v1/auth/jellyfin/quickconnect/initiate"))
            .respond_with(
                ResponseTemplate::new(200).set_body_string(r#"{"code":"123456","secret":"s"}"#),
            )
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/v1/auth/jellyfin/quickconnect/authenticate"))
            .and(body_json(serde_json::json!({"secret": "s"})))
            .respond_with(
                ResponseTemplate::new(200)
                    .insert_header("Set-Cookie", "connect.sid=abc; Path=/; HttpOnly")
                    .set_body_string("{}"),
            )
            .mount(&server)
            .await;
        Mock::given(method("GET"))
            .and(path("/api/v1/auth/me"))
            .and(header("Cookie", "connect.sid=abc"))
            .respond_with(ResponseTemplate::new(200).set_body_string("{}"))
            .mount(&server)
            .await;
        Mock::given(method("GET"))
            .and(path("/api/v1/auth/me"))
            .respond_with(ResponseTemplate::new(403))
            .with_priority(9)
            .mount(&server)
            .await;
        let client = RequestClient::new(server.uri(), None).unwrap();
        assert!(!client.is_signed_in().await.unwrap());
        let started = client.begin_sign_in().await.unwrap();
        assert_eq!(started.code, "123456");
        client.finish_sign_in(started.secret).await.unwrap();
        assert_eq!(client.session().as_deref(), Some("connect.sid=abc"));
        assert!(client.is_signed_in().await.unwrap());

        // Opened again with the saved session, then with one that has expired.
        let saved = RequestClient::new(server.uri(), client.session()).unwrap();
        assert!(saved.is_signed_in().await.unwrap());
        let expired = RequestClient::new(server.uri(), Some("connect.sid=old".into())).unwrap();
        assert!(!expired.is_signed_in().await.unwrap());
        client.sign_out().await;
        assert!(
            client.session().is_none(),
            "forgotten even if the server refuses"
        );
    }

    /// The gate in front of the server can want a cookie as well: neither replaces the other.
    #[tokio::test]
    async fn the_cookie_of_a_gate_goes_with_the_session() {
        let _table = crate::server_headers::TABLE_IN_USE.lock().await;
        let server = MockServer::start().await;
        Mock::given(method("GET"))
            .and(path("/api/v1/auth/me"))
            .and(header("Cookie", "gate=1; connect.sid=abc"))
            .respond_with(ResponseTemplate::new(200).set_body_string("{}"))
            .mount(&server)
            .await;
        crate::set_server_headers(vec![crate::ServerHeaders {
            address: server.uri(),
            headers: vec![crate::ServerHeader {
                name: "Cookie".into(),
                value: "gate=1".into(),
            }],
        }]);
        let client = RequestClient::new(server.uri(), Some("connect.sid=abc".into())).unwrap();
        assert!(client.is_signed_in().await.unwrap());
        crate::set_server_headers(Vec::new());
    }

    #[tokio::test]
    async fn a_search_keeps_films_and_series_with_their_state() {
        let server = MockServer::start().await;
        Mock::given(method("GET"))
            .and(path("/api/v1/search"))
            .respond_with(ResponseTemplate::new(200).set_body_string(
                r#"{"results":[
                {"id":1,"mediaType":"movie","title":"Alien","releaseDate":"1979-05-25","posterPath":"/a.jpg","mediaInfo":{"status":5}},
                {"id":2,"mediaType":"tv","name":"Alone","firstAirDate":"","overview":null,"mediaInfo":{"status":4}},
                {"id":3,"mediaType":"person","name":"Someone"},
                {"id":4,"mediaType":"movie","title":"New","posterPath":"https://elsewhere.example.com/x.jpg","mediaInfo":{"status":7}},
                {"id":5,"mediaType":"movie","title":""}]}"#,
            ))
            .mount(&server)
            .await;
        let client = RequestClient::new(server.uri(), Some("connect.sid=a".into())).unwrap();
        let found = client
            .search(" l'été & co ".into(), "fr".into())
            .await
            .unwrap();
        let read: Vec<_> = found
            .iter()
            .map(|t| (t.id, t.title.as_str(), t.year, t.status))
            .collect();
        assert_eq!(
            read,
            [
                (1, "Alien", Some(1979), RequestStatus::Available),
                (2, "Alone", None, RequestStatus::PartlyAvailable),
                (4, "New", None, RequestStatus::None),
            ]
        );
        assert_eq!(
            found[0].poster_url,
            Some(format!(
                "{}/imageproxy/tmdb/t/p/w300_and_h450_face/a.jpg",
                server.uri()
            ))
        );
        assert_eq!(found[2].poster_url, None, "never another website");
        let sent = server.received_requests().await.unwrap().pop().unwrap();
        assert_eq!(
            sent.url.query(),
            Some("query=l%27%C3%A9t%C3%A9%20%26%20co&page=1&language=fr")
        );
    }

    #[tokio::test]
    async fn it_says_whether_it_gives_the_posters() {
        for (status, body, expected) in [
            (200, r#"{"cacheImages":false}"#, false),
            (200, r#"{"cacheImages":true}"#, true),
            (200, "{}", true),
            (500, "", true),
        ] {
            let server = MockServer::start().await;
            Mock::given(method("GET"))
                .and(path("/api/v1/settings/public"))
                .respond_with(ResponseTemplate::new(status).set_body_string(body))
                .mount(&server)
                .await;
            let client = RequestClient::new(server.uri(), None).unwrap();
            assert_eq!(client.gives_posters().await, expected, "{status} {body}");
        }
    }

    #[tokio::test]
    async fn a_series_is_asked_for_with_all_its_seasons() {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/api/v1/request"))
            .and(body_json(
                serde_json::json!({"mediaType": "tv", "mediaId": 7, "seasons": "all"}),
            ))
            .respond_with(
                ResponseTemplate::new(201).set_body_string(r#"{"id":1,"media":{"status":3}}"#),
            )
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/v1/request"))
            .and(body_json(
                serde_json::json!({"mediaType": "movie", "mediaId": 8}),
            ))
            .respond_with(ResponseTemplate::new(409))
            .mount(&server)
            .await;
        let client = RequestClient::new(server.uri(), Some("connect.sid=a".into())).unwrap();
        assert_eq!(
            client.request(7, RequestKind::Tv).await.unwrap(),
            RequestStatus::Processing
        );
        let twice = client.request(8, RequestKind::Movie).await;
        assert!(matches!(
            twice,
            Err(JellyfinError::ServerError { code: 409, .. })
        ));
    }

    /// The session must not follow a redirection to another server.
    #[tokio::test]
    async fn a_redirection_is_refused() {
        let server = MockServer::start().await;
        Mock::given(method("GET"))
            .respond_with(
                ResponseTemplate::new(302).insert_header("Location", "https://evil.example.com/"),
            )
            .mount(&server)
            .await;
        let client = RequestClient::new(server.uri(), Some("connect.sid=a".into())).unwrap();
        assert!(matches!(
            client.search("x".into(), "fr".into()).await,
            Err(JellyfinError::InvalidInput(_))
        ));
    }
}
