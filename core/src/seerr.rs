//! Asking for a film or a series that the library does not have, through the user's own request server (Seerr, formerly
//! Jellyseerr and Overseerr). The posters come through it when it keeps them, otherwise from TMDB, as on its own pages.

use crate::JellyfinError;
use crate::profiles::is_local_address;
use reqwest::header::{COOKIE, HeaderValue};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::sync::{Mutex, MutexGuard, OnceLock};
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
    /// Its identifier on the Jellyfin server, once it is there.
    #[uniffi(default = None)]
    pub library_id: Option<String>,
}

/// Someone who plays in a film or a series, or made it.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct RequestablePerson {
    pub id: i64,
    pub name: String,
    pub role: String,
    pub picture_url: Option<String>,
}

/// What it takes to recognise a title before asking for it.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct RequestableDetails {
    pub title: RequestableTitle,
    pub tagline: String,
    pub backdrop_url: Option<String>,
    /// Of the film, or of an episode.
    pub minutes: Option<i32>,
    /// Out of ten.
    pub rating: Option<f64>,
    pub genres: Vec<String>,
    pub seasons: Option<i32>,
    /// On YouTube.
    pub trailer_url: Option<String>,
    pub cast: Vec<RequestablePerson>,
    /// Who directed the film, or created the series.
    pub made_by: Vec<String>,
    pub similar: Vec<RequestableTitle>,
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
#[serde(rename_all = "camelCase")]
struct MediaInfo {
    status: Option<i32>,
    jellyfin_media_id: Option<String>,
}

#[derive(Deserialize, Default)]
struct Page {
    #[serde(default)]
    results: Vec<SearchResult>,
}

#[derive(Deserialize)]
struct Named {
    name: Option<String>,
}

/// An actor, or someone of the crew.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Credit {
    id: i64,
    name: Option<String>,
    character: Option<String>,
    job: Option<String>,
    profile_path: Option<String>,
}

#[derive(Deserialize, Default)]
struct Credits {
    #[serde(default)]
    cast: Vec<Credit>,
    #[serde(default)]
    crew: Vec<Credit>,
}

#[derive(Deserialize)]
struct Video {
    site: Option<String>,
    key: Option<String>,
    #[serde(rename = "type")]
    kind: Option<String>,
}

/// `/movie/x` or `/tv/x`: most fields are missing for a title that nobody has described.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Details {
    #[serde(flatten)]
    title: SearchResult,
    tagline: Option<String>,
    backdrop_path: Option<String>,
    runtime: Option<i32>,
    episode_run_time: Option<Vec<i32>>,
    vote_average: Option<f64>,
    genres: Option<Vec<Named>>,
    number_of_seasons: Option<i32>,
    related_videos: Option<Vec<Video>>,
    credits: Option<Credits>,
    created_by: Option<Vec<Named>>,
}

/// Enough for a row of faces.
const CAST_SHOWN: usize = 20;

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

/// What is at an address, compared with the server already known.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AddressOwner {
    SameServer,
    SomethingElse,
    /// Nothing answers from here: it may be the address of another network.
    NoAnswer,
}

/// What the server says of itself to anyone, without a session.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PublicSettings {
    /// Off at first ("Enable Image Caching", in its settings).
    #[serde(default)]
    cache_images: bool,
    /// Made once, when the server is installed: no other one has it.
    #[serde(default)]
    vapid_public: String,
}

/// The address that answers on this network.
#[derive(Default)]
struct Route {
    address: Option<String>,
    /// Counts the changes of network: what was found on a former one is not kept.
    network: u64,
}

/// Time for an address to say which server it is.
const PROBE_TIME: Duration = Duration::from_secs(6);
/// Once a later address has answered, what is left to the better ones.
const HEAD_START: Duration = Duration::from_millis(800);
/// macOS refuses the very first connection of an app to the local network, then lets the next ones through.
const PROBE_RETRY_DELAY: Duration = Duration::from_millis(250);

/// Client of a request server, with one address or several (at home, away). The session is a cookie, saved by the app
/// like the Jellyfin token.
#[derive(uniffi::Object)]
pub struct RequestClient {
    http: Result<reqwest::Client, String>,
    /// The best one first. Never empty.
    addresses: Vec<String>,
    route: Mutex<Route>,
    /// Tells this server from the others. On another network, a local address can be that of anything.
    server_key: Mutex<Option<String>>,
    cookie: Mutex<Option<String>>,
    /// Does it hand out the posters? Once it has said so.
    gives_posters: OnceLock<bool>,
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

fn api(base: &str, path: &str) -> String {
    format!("{base}/api/v1{path}")
}

/// `pictures`: where they are ("https://image.tmdb.org").
fn picture(path: Option<String>, size: &str, pictures: &str) -> Option<String> {
    path.filter(|p| p.starts_with('/') && !p.contains(".."))
        .map(|p| format!("{pictures}/t/p/{size}{p}"))
}

/// The first trailer, otherwise a teaser. Its address is made here: the one of the answer could lead anywhere.
fn trailer(videos: &[Video]) -> Option<String> {
    let key = |kind: &str| {
        videos.iter().find_map(|video| {
            let key = video.key.as_deref()?;
            let is_safe = !key.is_empty()
                && key
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_');
            (video.site.as_deref() == Some("YouTube")
                && video.kind.as_deref() == Some(kind)
                && is_safe)
                .then_some(key)
        })
    };
    key("Trailer")
        .or_else(|| key("Teaser"))
        .map(|key| format!("https://www.youtube.com/watch?v={key}"))
}

fn locked<T>(value: &Mutex<T>) -> MutexGuard<'_, T> {
    value.lock().unwrap_or_else(|e| e.into_inner())
}

/// Asked without the session: it is not known yet who answers.
async fn public_settings(
    http: &reqwest::Client,
    address: &str,
) -> Result<PublicSettings, JellyfinError> {
    let ask = || {
        http.get(api(address, "/settings/public"))
            .timeout(PROBE_TIME)
            .send()
    };
    let response = match ask().await {
        Err(error) if error.is_connect() => {
            tokio::time::sleep(PROBE_RETRY_DELAY).await;
            ask().await?
        }
        other => other?,
    };
    if !response.status().is_success() {
        let status = response.status();
        return Err(JellyfinError::from_status(status, "public settings".into()));
    }
    Ok(response.json().await?)
}

#[uniffi::export(async_runtime = "tokio")]
impl RequestClient {
    /// `session`, `server_key`: those saved after a sign-in. Without the key, only the first address is used.
    #[uniffi::constructor]
    pub fn new(
        addresses: Vec<String>,
        session: Option<String>,
        server_key: Option<String>,
    ) -> Result<Self, JellyfinError> {
        let mut clean: Vec<String> = Vec::new();
        for address in &addresses {
            let address = clean_address(address)?;
            if !clean.contains(&address) {
                clean.push(address);
            }
        }
        if clean.is_empty() {
            return Err(JellyfinError::InvalidInput("no address".into()));
        }
        // At home, the local one is faster and works without the internet.
        clean.sort_by_key(|address| !is_local_address(address));
        Ok(Self {
            http: reqwest::Client::builder()
                .connect_timeout(Duration::from_secs(5))
                .timeout(Duration::from_secs(20))
                // The cookie goes with every request: never to another server.
                .redirect(reqwest::redirect::Policy::none())
                .build()
                .map_err(|e| e.to_string()),
            addresses: clean,
            route: Mutex::default(),
            server_key: Mutex::new(server_key.filter(|k| !k.is_empty())),
            cookie: Mutex::new(session.filter(|s| !s.is_empty())),
            gives_posters: OnceLock::new(),
        })
    }

    /// The best one first.
    pub fn addresses(&self) -> Vec<String> {
        self.addresses.clone()
    }

    /// Session to save. It gives access to the account: kept like a password.
    pub fn session(&self) -> Option<String> {
        locked(&self.cookie).clone()
    }

    /// To save with the session, once the server has given it.
    pub fn server_key(&self) -> Option<String> {
        locked(&self.server_key).clone()
    }

    /// The address is chosen again at the next question.
    pub fn network_changed(&self) {
        let mut route = locked(&self.route);
        route.address = None;
        route.network += 1;
    }

    /// Whose address is it? Asked without the session.
    pub async fn owner_of(&self, address: String) -> Result<AddressOwner, JellyfinError> {
        let address = clean_address(&address)?;
        if self.server_key().is_none() {
            // Signed in before the key was kept.
            self.learn(&self.public_settings(&self.addresses[0]).await?);
        }
        let Some(key) = self.server_key() else {
            return Err(JellyfinError::Decode("this server has no key".into()));
        };
        Ok(match self.public_settings(&address).await {
            Ok(settings) if settings.vapid_public == key => AddressOwner::SameServer,
            Err(JellyfinError::ServerUnreachable(_) | JellyfinError::Network(_)) => {
                AddressOwner::NoAnswer
            }
            _ => AddressOwner::SomethingElse,
        })
    }

    /// Is this really a request server, reachable?
    pub async fn check(&self) -> Result<(), JellyfinError> {
        #[derive(Deserialize)]
        struct Status {
            version: String,
        }
        let status: Status = self
            .send(self.http()?.get(self.url("/status").await?))
            .await?
            .json()
            .await?;
        if status.version.is_empty() {
            return Err(JellyfinError::Decode("no version".into()));
        }
        if self.server_key().is_none()
            && let Ok(settings) = self.public_settings(&self.addresses[0]).await
        {
            self.learn(&settings);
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
        let url = self.url("/auth/jellyfin/quickconnect/initiate").await?;
        let started: Started = self.send(self.http()?.post(url)).await?.json().await?;
        Ok(RequestSignIn {
            code: started.code,
            secret: started.secret,
        })
    }

    /// Ends the sign-in once the code is approved.
    pub async fn finish_sign_in(&self, secret: String) -> Result<(), JellyfinError> {
        let url = self.url("/auth/jellyfin/quickconnect/authenticate").await?;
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
        let url = self.url("/auth/jellyfin").await?;
        let request = self.http()?.post(url).json(&body);
        self.sign_in(request).await
    }

    /// Is the saved session still valid?
    pub async fn is_signed_in(&self) -> Result<bool, JellyfinError> {
        if self.session().is_none() {
            return Ok(false);
        }
        let url = self.url("/auth/me").await?;
        match self.send(self.http()?.get(url)).await {
            Ok(_) => Ok(true),
            Err(JellyfinError::Unauthorized | JellyfinError::Forbidden(_)) => Ok(false),
            Err(other) => Err(other),
        }
    }

    /// Ends the session on the server. The app forgets it whatever the answer.
    pub async fn sign_out(&self) {
        if let (Ok(http), Ok(url)) = (self.http(), self.url("/auth/logout").await) {
            let _ = self.send(http.post(url)).await;
        }
        *locked(&self.cookie) = None;
    }

    /// Films and series matching a text, whether the library has them or not, in the order of the site of this server: it shows
    /// three pages at first. `language`: of the titles ("fr").
    pub async fn search(
        &self,
        text: String,
        language: String,
    ) -> Result<Vec<RequestableTitle>, JellyfinError> {
        let text = text.trim();
        if text.is_empty() {
            return Ok(Vec::new());
        }
        let base = self.base().await?;
        let (first, second, third, gives_posters) = tokio::join!(
            self.found(&base, text, 1, &language),
            self.found(&base, text, 2, &language),
            self.found(&base, text, 3, &language),
            self.gives_posters(&base)
        );
        let mut results = first?;
        // The best ones are there: the page does without the others.
        results.extend([second, third].into_iter().flatten().flatten());
        let pictures = Self::pictures(&base, gives_posters);
        // With "year:2021", the server answers the same page each time.
        let mut known = HashSet::new();
        Ok(results
            .into_iter()
            .filter(|r| known.insert((r.media_type.clone(), r.id)))
            .filter_map(|r| Self::title(r, &pictures))
            .collect())
    }

    /// The presentation of a title, with others like it. `language`: of its texts ("fr").
    pub async fn details(
        &self,
        id: i64,
        kind: RequestKind,
        language: String,
    ) -> Result<RequestableDetails, JellyfinError> {
        let base = self.base().await?;
        let name = match kind {
            RequestKind::Movie => "movie",
            RequestKind::Tv => "tv",
        };
        let address = api(&base, &format!("/{name}/{id}"));
        let language = [("language", language.as_str())];
        let http = self.http()?;
        let (answer, liked, gives_posters) = tokio::join!(
            self.send(http.get(&address).query(&language)),
            self.titles(
                http.get(format!("{address}/recommendations"))
                    .query(&language)
            ),
            self.gives_posters(&base)
        );
        let found: Details = answer?.json().await?;
        // What people who liked it also liked; for a title little known, what looks like it. The page does without.
        let similar = match liked {
            Ok(titles) if !titles.is_empty() => titles,
            _ => self
                .titles(http.get(format!("{address}/similar")).query(&language))
                .await
                .unwrap_or_default(),
        };
        Self::presentation(found, similar, kind, &Self::pictures(&base, gives_posters))
            .ok_or_else(|| JellyfinError::Decode("a title without a name".into()))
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
        let url = self.url("/request").await?;
        let request = self.http()?.post(url).json(&body);
        let created: Created = self.send(request).await?.json().await?;
        Ok(match status_of(created.media.as_ref()) {
            RequestStatus::None => RequestStatus::Pending,
            status => status,
        })
    }
}

impl RequestClient {
    /// Where the pictures are. They are asked for without the session nor anything else about the account.
    fn pictures(base: &str, gives_posters: bool) -> String {
        if gives_posters {
            format!("{base}/imageproxy/tmdb")
        } else {
            "https://image.tmdb.org".into()
        }
    }

    async fn titles(
        &self,
        request: reqwest::RequestBuilder,
    ) -> Result<Vec<SearchResult>, JellyfinError> {
        Ok(self.send(request).await?.json::<Page>().await?.results)
    }

    /// A page of 20 results: films, series and people.
    async fn found(
        &self,
        base: &str,
        text: &str,
        page: u32,
        language: &str,
    ) -> Result<Vec<SearchResult>, JellyfinError> {
        let mut url = reqwest::Url::parse(&api(base, "/search"))
            .map_err(|_| JellyfinError::InvalidInput("address of the request server".into()))?;
        // This server refuses the "+" that usually stands for a space.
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
            "query={}&page={page}&language={}",
            encoded(text),
            encoded(language)
        )));
        self.titles(self.http()?.get(url)).await
    }

    fn presentation(
        found: Details,
        similar: Vec<SearchResult>,
        kind: RequestKind,
        pictures: &str,
    ) -> Option<RequestableDetails> {
        let media_type = match kind {
            RequestKind::Movie => "movie",
            RequestKind::Tv => "tv",
        };
        let titled = |mut result: SearchResult| {
            // Only said where films and series are mixed.
            result.media_type = media_type.into();
            Self::title(result, pictures)
        };
        let id = found.title.id;
        let picture = |path: Option<String>, size: &str| picture(path, size, pictures);
        let names = |list: Option<Vec<Named>>| -> Vec<String> {
            list.unwrap_or_default()
                .into_iter()
                .filter_map(|n| n.name.filter(|n| !n.is_empty()))
                .collect()
        };
        let credits = found.credits.unwrap_or_default();
        let directors = credits.crew.into_iter().filter_map(|person| {
            (person.job.as_deref() == Some("Director")).then_some(person.name)?
        });
        let made_by = match kind {
            RequestKind::Movie => directors.collect(),
            RequestKind::Tv => names(found.created_by),
        };
        Some(RequestableDetails {
            title: titled(found.title)?,
            tagline: found.tagline.unwrap_or_default(),
            backdrop_url: picture(found.backdrop_path, "w1920_and_h1080_multi_faces"),
            minutes: found
                .runtime
                .or_else(|| found.episode_run_time?.first().copied())
                .filter(|minutes| *minutes > 0),
            rating: found.vote_average.filter(|rating| *rating > 0.0),
            genres: names(found.genres),
            seasons: found.number_of_seasons.filter(|count| *count > 0),
            trailer_url: trailer(&found.related_videos.unwrap_or_default()),
            cast: credits
                .cast
                .into_iter()
                .filter_map(|person| {
                    Some(RequestablePerson {
                        id: person.id,
                        name: person.name.filter(|n| !n.is_empty())?,
                        role: person.character.unwrap_or_default(),
                        picture_url: picture(person.profile_path, "w300_and_h450_face"),
                    })
                })
                .take(CAST_SHOWN)
                .collect(),
            made_by,
            similar: similar
                .into_iter()
                .filter(|other| other.id != id)
                .filter_map(titled)
                .collect(),
        })
    }

    /// Where to ask: the best address that answers on this network, once it has shown to be this server. The session goes
    /// nowhere else.
    async fn base(&self) -> Result<String, JellyfinError> {
        let network = {
            let route = locked(&self.route);
            if let Some(address) = &route.address {
                return Ok(address.clone());
            }
            route.network
        };
        // First sign-in, or saved before the key was: there is a single address, and nothing to compare it with.
        let Some(key) = self.server_key() else {
            return Ok(self.addresses[0].clone());
        };
        let mut probes = tokio::task::JoinSet::new();
        for (rank, address) in self.addresses.iter().cloned().enumerate() {
            let http = self.http()?.clone();
            probes.spawn(async move { (rank, public_settings(&http, &address).await) });
        }
        let mut best: Option<usize> = None;
        let mut deadline = tokio::time::Instant::now() + PROBE_TIME;
        while best != Some(0) {
            match tokio::time::timeout_at(deadline, probes.join_next()).await {
                Ok(Some(Ok((rank, Ok(settings))))) if settings.vapid_public == key => {
                    self.learn(&settings);
                    best = Some(best.map_or(rank, |b| b.min(rank)));
                    deadline = deadline.min(tokio::time::Instant::now() + HEAD_START);
                }
                Ok(Some(_)) => {}
                Ok(None) | Err(_) => break,
            }
        }
        let address = best
            .map(|rank| self.addresses[rank].clone())
            .ok_or_else(|| {
                JellyfinError::ServerUnreachable("no address of the request server answers".into())
            })?;
        let mut route = locked(&self.route);
        if route.network == network {
            route.address = Some(address.clone());
        }
        Ok(address)
    }

    async fn public_settings(&self, address: &str) -> Result<PublicSettings, JellyfinError> {
        public_settings(self.http()?, address).await
    }

    /// Keeps what the server says of itself.
    fn learn(&self, settings: &PublicSettings) {
        let _ = self.gives_posters.set(settings.cache_images);
        let mut key = locked(&self.server_key);
        if key.is_none() && !settings.vapid_public.is_empty() {
            *key = Some(settings.vapid_public.clone());
        }
    }

    /// Does this server hand out the posters itself?
    async fn gives_posters(&self, base: &str) -> bool {
        if self.gives_posters.get().is_none()
            && let Ok(settings) = self.public_settings(base).await
        {
            self.learn(&settings);
        }
        // Not known: asked again at the next search.
        self.gives_posters.get().copied().unwrap_or(false)
    }

    fn http(&self) -> Result<&reqwest::Client, JellyfinError> {
        self.http
            .as_ref()
            .map_err(|e| JellyfinError::Network(format!("HTTP client unavailable: {e}")))
    }

    async fn url(&self, path: &str) -> Result<String, JellyfinError> {
        Ok(api(&self.base().await?, path))
    }

    /// `pictures`: where the posters are ("https://image.tmdb.org").
    fn title(result: SearchResult, pictures: &str) -> Option<RequestableTitle> {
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
            poster_url: picture(result.poster_path, "w300_and_h450_face", pictures),
            status: status_of(result.media_info.as_ref()),
            library_id: result
                .media_info
                .and_then(|info| info.jellyfin_media_id)
                .filter(|id| !id.is_empty()),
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
        *locked(&self.cookie) = Some(cookie);
        Ok(())
    }

    async fn send(
        &self,
        request: reqwest::RequestBuilder,
    ) -> Result<reqwest::Response, JellyfinError> {
        let mut headers = reqwest::header::HeaderMap::new();
        if let Some(session) = self.session() {
            let mut value = HeaderValue::from_str(&session)
                .map_err(|_| JellyfinError::InvalidInput("session".into()))?;
            value.set_sensitive(true);
            headers.insert(COOKIE, value);
        }
        let response = match request.headers(headers).send().await {
            Ok(response) => response,
            Err(error) => {
                // Another address may answer.
                locked(&self.route).address = None;
                return Err(error.into());
            }
        };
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
        let client = RequestClient::new(vec![server.uri()], None, None).unwrap();
        assert!(!client.is_signed_in().await.unwrap());
        let started = client.begin_sign_in().await.unwrap();
        assert_eq!(started.code, "123456");
        client.finish_sign_in(started.secret).await.unwrap();
        assert_eq!(client.session().as_deref(), Some("connect.sid=abc"));
        assert!(client.is_signed_in().await.unwrap());

        // Opened again with the saved session, then with one that has expired.
        let saved = RequestClient::new(vec![server.uri()], client.session(), None).unwrap();
        assert!(saved.is_signed_in().await.unwrap());
        let expired =
            RequestClient::new(vec![server.uri()], Some("connect.sid=old".into()), None).unwrap();
        assert!(!expired.is_signed_in().await.unwrap());
        client.sign_out().await;
        assert!(
            client.session().is_none(),
            "forgotten even if the server refuses"
        );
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
        let client =
            RequestClient::new(vec![server.uri()], Some("connect.sid=a".into()), None).unwrap();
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
            found[0].poster_url.as_deref(),
            Some("https://image.tmdb.org/t/p/w300_and_h450_face/a.jpg")
        );
        assert_eq!(found[2].poster_url, None, "not any website");
        let asked = server.received_requests().await.unwrap();
        assert!(asked.iter().any(
            |r| r.url.query() == Some("query=l%27%C3%A9t%C3%A9%20%26%20co&page=1&language=fr")
        ));

        // Whether it keeps the pictures, once it has said so: a passing failure no longer matters.
        for (keeps, body) in [
            (false, r#"{"cacheImages":false}"#),
            (true, r#"{"cacheImages":true}"#),
        ] {
            let client =
                RequestClient::new(vec![server.uri()], Some("connect.sid=a".into()), None).unwrap();
            Mock::given(method("GET"))
                .and(path("/api/v1/settings/public"))
                .respond_with(ResponseTemplate::new(200).set_body_string(body))
                .up_to_n_times(1)
                .mount(&server)
                .await;
            for _ in 0..2 {
                let found = client.search("x".into(), "fr".into()).await.unwrap();
                let poster = found[0].poster_url.clone().unwrap();
                assert_eq!(poster.starts_with(&server.uri()), keeps, "{poster}");
                assert!(poster.ends_with("/t/p/w300_and_h450_face/a.jpg"));
            }
        }
    }

    #[tokio::test]
    async fn the_presentation_of_a_title() {
        let server = MockServer::start().await;
        let answers = [
            (
                "/api/v1/movie/1",
                r#"{"id":1,"title":"Alien","releaseDate":"1979-05-25","overview":"In space.","tagline":"Nobody hears you.",
                "posterPath":"/p.jpg","backdropPath":"/b.jpg","runtime":117,"voteAverage":8.2,"genres":[{"id":1,"name":"Horror"}],
                "relatedVideos":[
                    {"site":"YouTube","key":"first","type":"Teaser","url":"https://elsewhere.example.com"},
                    {"site":"Vimeo","key":"no","type":"Trailer"},
                    {"site":"YouTube","key":"a&b=c","type":"Trailer"},
                    {"site":"YouTube","key":"jQ5lPt9edzQ","type":"Trailer"}],
                "credits":{"cast":[
                    {"id":10,"name":"Sigourney Weaver","character":"Ripley","profilePath":"/w.jpg"},
                    {"id":11,"name":"","character":"Nobody"},
                    {"id":12,"name":"John Hurt"}],
                  "crew":[{"id":13,"name":"Ridley Scott","job":"Director"},{"id":14,"name":"Someone","job":"Editor"}]},
                "mediaInfo":{"status":5,"jellyfinMediaId":"abc"}}"#,
            ),
            (
                "/api/v1/movie/1/recommendations",
                r#"{"results":[{"id":1,"title":"Alien"},{"id":2,"title":"Aliens","mediaInfo":{"status":1}}]}"#,
            ),
            // Little known: nothing but a name, and no recommendation.
            (
                "/api/v1/tv/7",
                r#"{"id":7,"name":"Small","runtime":null,"episodeRunTime":[],"voteAverage":0,"createdBy":[{"id":1,"name":"Her"}],
                "numberOfSeasons":2,"posterPath":null,"mediaInfo":null}"#,
            ),
            ("/api/v1/tv/7/recommendations", r#"{"results":[]}"#),
            (
                "/api/v1/tv/7/similar",
                r#"{"results":[{"id":8,"name":"Other"}]}"#,
            ),
        ];
        for (address, body) in answers {
            Mock::given(method("GET"))
                .and(path(address))
                .and(wiremock::matchers::query_param("language", "fr"))
                .and(header("cookie", "connect.sid=a"))
                .respond_with(ResponseTemplate::new(200).set_body_string(body))
                .mount(&server)
                .await;
        }
        let client =
            RequestClient::new(vec![server.uri()], Some("connect.sid=a".into()), None).unwrap();
        let alien = client
            .details(1, RequestKind::Movie, "fr".into())
            .await
            .unwrap();
        assert_eq!(alien.title.title, "Alien");
        assert_eq!(alien.title.kind, RequestKind::Movie);
        assert_eq!(alien.title.library_id.as_deref(), Some("abc"));
        assert_eq!((alien.minutes, alien.rating), (Some(117), Some(8.2)));
        assert_eq!(alien.genres, ["Horror"]);
        assert_eq!(
            alien.trailer_url.as_deref(),
            Some("https://www.youtube.com/watch?v=jQ5lPt9edzQ"),
            "a real trailer first, and never an address given by the answer"
        );
        let cast: Vec<_> = alien
            .cast
            .iter()
            .map(|p| (p.name.as_str(), p.role.as_str()))
            .collect();
        assert_eq!(cast, [("Sigourney Weaver", "Ripley"), ("John Hurt", "")]);
        assert_eq!(alien.made_by, ["Ridley Scott"]);
        assert!(alien.backdrop_url.unwrap().ends_with("/b.jpg"));
        let similar: Vec<_> = alien.similar.iter().map(|t| (t.id, t.kind)).collect();
        assert_eq!(similar, [(2, RequestKind::Movie)], "not itself");

        let small = client
            .details(7, RequestKind::Tv, "fr".into())
            .await
            .unwrap();
        assert_eq!(
            (small.minutes, small.rating, small.seasons),
            (None, None, Some(2))
        );
        assert_eq!(small.made_by, ["Her"]);
        assert_eq!((small.trailer_url, small.backdrop_url), (None, None));
        assert_eq!(small.title.status, RequestStatus::None);
        assert_eq!(small.similar[0].title, "Other");

        assert!(
            matches!(
                client.details(99, RequestKind::Movie, "fr".into()).await,
                Err(JellyfinError::NotFound(_))
            ),
            "the page says so"
        );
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
        let client =
            RequestClient::new(vec![server.uri()], Some("connect.sid=a".into()), None).unwrap();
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
        let client =
            RequestClient::new(vec![server.uri()], Some("connect.sid=a".into()), None).unwrap();
        assert!(matches!(
            client.search("x".into(), "fr".into()).await,
            Err(JellyfinError::InvalidInput(_))
        ));
    }

    /// Like its site: three pages, in order, each title once.
    #[tokio::test]
    async fn a_search_reads_three_pages() {
        use wiremock::matchers::query_param;
        let server = MockServer::start().await;
        let page = async |number: &str, answer: ResponseTemplate| {
            Mock::given(method("GET"))
                .and(path("/api/v1/search"))
                .and(query_param("page", number))
                .respond_with(answer)
                .mount(&server)
                .await;
        };
        let titles = |ids: &[(i64, &str)]| {
            let all: Vec<_> = ids
                .iter()
                .map(|(id, kind)| {
                    format!(r#"{{"id":{id},"mediaType":"{kind}","title":"Title {id}"}}"#)
                })
                .collect();
            ResponseTemplate::new(200)
                .set_body_string(format!(r#"{{"results":[{}]}}"#, all.join(",")))
        };
        page("1", titles(&[(7, "movie"), (3, "tv")])).await;
        page("2", titles(&[(3, "tv"), (3, "movie")])).await;
        page("3", ResponseTemplate::new(500)).await;
        let client =
            RequestClient::new(vec![server.uri()], Some("connect.sid=a".into()), None).unwrap();
        let found = client.search("dune".into(), "fr".into()).await.unwrap();
        let read: Vec<_> = found.iter().map(|t| (t.id, t.kind)).collect();
        assert_eq!(
            read,
            [
                (7, RequestKind::Movie),
                (3, RequestKind::Tv),
                (3, RequestKind::Movie)
            ],
            "the third page failed: the others are enough"
        );
    }

    async fn request_server(key: &str) -> MockServer {
        let server = MockServer::start().await;
        let settings = format!(r#"{{"cacheImages":true,"vapidPublic":"{key}"}}"#);
        Mock::given(method("GET"))
            .and(path("/api/v1/settings/public"))
            .respond_with(ResponseTemplate::new(200).set_body_string(settings))
            .mount(&server)
            .await;
        Mock::given(method("GET"))
            .and(path("/api/v1/search"))
            .respond_with(ResponseTemplate::new(200).set_body_string(
                r#"{"results":[{"id":1,"mediaType":"movie","title":"Alien","posterPath":"/a.jpg"}]}"#,
            ))
            .mount(&server)
            .await;
        server
    }

    async fn had_the_session(server: &MockServer) -> bool {
        let asked = server.received_requests().await.unwrap();
        asked.iter().any(|r| r.headers.contains_key("cookie"))
    }

    const NOBODY: &str = "http://127.0.0.1:1";

    /// On another network, the local address can be that of anything: the session only goes to the right server.
    #[tokio::test]
    async fn the_address_of_this_server_that_answers() {
        let (stranger, ours) = (request_server("other").await, request_server("ours").await);
        let client = RequestClient::new(
            vec![NOBODY.into(), stranger.uri(), ours.uri()],
            Some("connect.sid=a".into()),
            Some("ours".into()),
        )
        .unwrap();
        let found = client.search("x".into(), "fr".into()).await.unwrap();
        let poster = found[0].poster_url.clone().unwrap();
        assert!(poster.starts_with(&ours.uri()), "{poster}");
        assert!(had_the_session(&ours).await);
        assert!(!had_the_session(&stranger).await);

        // Chosen once, until the network changes.
        let probes = |requests: Vec<wiremock::Request>| {
            requests
                .iter()
                .filter(|r| r.url.path().ends_with("/settings/public"))
                .count()
        };
        client.search("y".into(), "fr".into()).await.unwrap();
        assert_eq!(probes(ours.received_requests().await.unwrap()), 1);
        client.network_changed();
        client.search("z".into(), "fr".into()).await.unwrap();
        assert_eq!(probes(ours.received_requests().await.unwrap()), 2);

        let lost = RequestClient::new(
            vec![stranger.uri()],
            Some("connect.sid=a".into()),
            Some("ours".into()),
        )
        .unwrap();
        assert!(matches!(
            lost.search("x".into(), "fr".into()).await,
            Err(JellyfinError::ServerUnreachable(_))
        ));
        assert!(!had_the_session(&stranger).await);
    }

    /// The best address is waited for a little, not for ever.
    #[tokio::test]
    async fn the_best_address_first() {
        let (slow, other) = (MockServer::start().await, request_server("ours").await);
        for (delay, is_first) in [(150, true), (5000, false)] {
            slow.reset().await;
            Mock::given(method("GET"))
                .respond_with(
                    ResponseTemplate::new(200)
                        .set_body_string(r#"{"vapidPublic":"ours"}"#)
                        .set_delay(Duration::from_millis(delay)),
                )
                .mount(&slow)
                .await;
            let client =
                RequestClient::new(vec![slow.uri(), other.uri()], None, Some("ours".into()))
                    .unwrap();
            let start = std::time::Instant::now();
            let expected = if is_first { slow.uri() } else { other.uri() };
            assert_eq!(client.base().await.unwrap(), expected);
            assert!(start.elapsed() < Duration::from_secs(3));
        }

        let addresses = vec![
            "https://ask.example.com".into(),
            "nas.local:5055".into(),
            "https://ask.example.com/".into(),
        ];
        let client = RequestClient::new(addresses, None, None).unwrap();
        assert_eq!(
            client.addresses(),
            ["http://nas.local:5055", "https://ask.example.com"]
        );
        assert!(RequestClient::new(vec![], None, None).is_err());
    }

    #[tokio::test]
    async fn whose_address_it_is() {
        let (ours, outside) = (request_server("ours").await, request_server("ours").await);
        let stranger = request_server("other").await;
        let website = MockServer::start().await;
        let client =
            RequestClient::new(vec![ours.uri()], Some("connect.sid=a".into()), None).unwrap();
        for (address, owner) in [
            (outside.uri(), AddressOwner::SameServer),
            (stranger.uri(), AddressOwner::SomethingElse),
            (website.uri(), AddressOwner::SomethingElse),
            (NOBODY.into(), AddressOwner::NoAnswer),
        ] {
            assert_eq!(
                client.owner_of(address.clone()).await.unwrap(),
                owner,
                "{address}"
            );
        }
        assert_eq!(client.server_key().as_deref(), Some("ours"));
        for server in [&outside, &stranger, &website] {
            assert!(!had_the_session(server).await);
        }
        assert!(client.owner_of("ftp://example.com".into()).await.is_err());

        // Too old to say who it is.
        let old = request_server("").await;
        let client = RequestClient::new(vec![old.uri()], None, None).unwrap();
        assert!(client.owner_of(ours.uri()).await.is_err());
    }
}
