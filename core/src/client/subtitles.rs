//! Subtitles looked for on the web by the server, through its plugins (OpenSubtitles…). The app itself only talks to the
//! server.

use super::*;

/// The server asks other sites, one after the other.
const SEARCH_TIMEOUT: Duration = Duration::from_secs(60);

/// Subtitles found by the server.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct OnlineSubtitle {
    pub id: String,
    /// Often the name of the file they were made for.
    pub name: String,
    pub provider: String,
    pub format: Option<String>,
    pub rating: Option<f32>,
    pub downloads: Option<i64>,
    /// Made for exactly this file: in step with it.
    pub is_exact_match: bool,
    pub is_machine_translated: bool,
    pub is_forced: bool,
    pub is_hearing_impaired: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct ServerSubtitle {
    id: String,
    name: Option<String>,
    provider_name: Option<String>,
    format: Option<String>,
    community_rating: Option<f32>,
    download_count: Option<i64>,
    is_hash_match: Option<bool>,
    ai_translated: Option<bool>,
    machine_translated: Option<bool>,
    forced: Option<bool>,
    hearing_impaired: Option<bool>,
}

impl From<ServerSubtitle> for OnlineSubtitle {
    fn from(s: ServerSubtitle) -> Self {
        Self {
            id: s.id,
            name: s.name.unwrap_or_default().trim().to_string(),
            provider: s.provider_name.unwrap_or_default(),
            format: s.format.filter(|f| !f.is_empty()),
            rating: s.community_rating.filter(|r| *r > 0.0),
            downloads: s.download_count.filter(|n| *n > 0),
            is_exact_match: s.is_hash_match.unwrap_or_default(),
            is_machine_translated: s.ai_translated.unwrap_or_default()
                || s.machine_translated.unwrap_or_default(),
            is_forced: s.forced.unwrap_or_default(),
            is_hearing_impaired: s.hearing_impaired.unwrap_or_default(),
        }
    }
}

/// Best first: made for this file, then written by people, then the most used.
fn sorted(mut found: Vec<OnlineSubtitle>) -> Vec<OnlineSubtitle> {
    found.sort_by_key(|s| {
        (
            !s.is_exact_match,
            s.is_machine_translated,
            std::cmp::Reverse(s.downloads.unwrap_or(0)),
        )
    });
    found
}

#[uniffi::export(async_runtime = "tokio")]
impl JellyfinClient {
    /// Subtitles for a video in a language ("fr"). `item_id`: the file played, when the item has several.
    pub async fn search_online_subtitles(
        &self,
        item_id: String,
        language: String,
    ) -> Result<Vec<OnlineSubtitle>, JellyfinError> {
        let path = self.remote_subtitles_url(&item_id, &crate::language::for_server(&language))?;
        let request = self.http()?.get(path).timeout(SEARCH_TIMEOUT);
        let found: Vec<ServerSubtitle> = self.send(request).await?.json().await?;
        Ok(sorted(found.into_iter().map(Into::into).collect()))
    }

    /// Asks the server to download these subtitles next to the video, for everyone. It answers "done" even when it
    /// failed: they exist once `external_subtitles` lists them.
    pub async fn download_online_subtitle(
        &self,
        item_id: String,
        subtitle_id: String,
    ) -> Result<(), JellyfinError> {
        let path = self.remote_subtitles_url(&item_id, &subtitle_id)?;
        let request = self.http()?.post(path).timeout(SEARCH_TIMEOUT);
        self.send(request).await?;
        Ok(())
    }
}

impl JellyfinClient {
    /// `last`: language or identifier. It comes from another site through the server: written as a single part of the
    /// address, whatever it contains.
    fn remote_subtitles_url(
        &self,
        item_id: &str,
        last: &str,
    ) -> Result<reqwest::Url, JellyfinError> {
        let invalid = || JellyfinError::InvalidInput("subtitles address".into());
        if [item_id, last]
            .iter()
            .any(|part| matches!(*part, "" | "." | ".."))
        {
            return Err(invalid());
        }
        let mut url = reqwest::Url::parse(&self.url("/Items")).map_err(|_| invalid())?;
        url.path_segments_mut().map_err(|()| invalid())?.extend([
            item_id,
            "RemoteSearch",
            "Subtitles",
            last,
        ]);
        Ok(url)
    }
}
