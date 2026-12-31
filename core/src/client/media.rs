use super::*;

// Images, streams, subtitles, playback reports and watched state.
#[uniffi::export(async_runtime = "tokio")]
impl JellyfinClient {
    /// Address of an image (poster, background or logo). No need to be signed in.
    /// If `tag` is provided, it is added to the address: the image is reloaded when it changes on the server.
    pub fn image_url(
        &self,
        item_id: &str,
        kind: ImageKind,
        max_height: u32,
        tag: Option<String>,
    ) -> String {
        let kind = match kind {
            ImageKind::Primary => "Primary",
            ImageKind::Backdrop => "Backdrop",
            ImageKind::Logo => "Logo",
        };
        let tag = tag
            .map(|t| {
                // Jellyfin tags are hexadecimal: any other character is dropped.
                t.chars()
                    .filter(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_')
                    .collect::<String>()
            })
            .filter(|t| !t.is_empty())
            .map(|t| format!("&tag={t}"))
            .unwrap_or_default();
        format!(
            "{}/Items/{item_id}/Images/{kind}?maxHeight={max_height}&quality=90{tag}",
            self.server_url()
        )
    }

    /// Segments spotted (intro, credits…) of an item. Empty if the server does not offer them (before 10.10)
    /// or if the plugin analysed nothing: this is never an error for playback.
    pub async fn media_segments(&self, item_id: String) -> Vec<MediaSegment> {
        let path = format!("/MediaSegments/{item_id}");
        let response: Result<ItemsResponse<MediaSegment>, _> = self.get_json(&path, &[]).await;
        let mut segments: Vec<MediaSegment> = response
            .map(|r| r.items)
            .unwrap_or_default()
            .into_iter()
            .filter(|s| s.end_ticks > s.start_ticks)
            .collect();
        segments.sort_by_key(|s| s.start_ticks);
        segments
    }

    /// Pictures of the seek bar for an item (`source_id`: the version played). None if the server made none: the
    /// bar then only shows the time, this is never an error for playback.
    pub async fn trickplay(
        &self,
        item_id: String,
        source_id: Option<String>,
    ) -> Option<TrickplayInfo> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Item {
            #[serde(default)]
            trickplay: Option<TrickplayManifest>,
            #[serde(default)]
            media_sources: Vec<Source>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Source {
            id: String,
        }
        let user_id = self.user_id().ok()?;
        let response: ItemsResponse<Item> = self
            .get_json(
                "/Items",
                &[
                    ("userId", user_id.as_str()),
                    ("ids", item_id.as_str()),
                    ("fields", "Trickplay,MediaSources"),
                ],
            )
            .await
            .ok()?;
        let item = response.items.into_iter().next()?;
        // Without a chosen version, the server plays the first file: these are the pictures of that one.
        let played = source_id.or_else(|| item.media_sources.first().map(|s| s.id.clone()));
        choose_trickplay(&item.trickplay?, played.as_deref().unwrap_or(&item_id))
    }

    /// One sheet of thumbnails (JPEG). Unlike the posters, the server only gives it to a signed-in user.
    pub async fn trickplay_sheet(
        &self,
        info: TrickplayInfo,
        sheet: u32,
    ) -> Result<Vec<u8>, JellyfinError> {
        // The file, not the item, also in the path: before Jellyfin 12 the server ignores `mediaSourceId` here.
        let path = format!(
            "/Videos/{}/Trickplay/{}/{sheet}.jpg",
            info.source_id, info.width
        );
        let request = self
            .http()?
            .get(self.url(&path))
            .query(&[("mediaSourceId", info.source_id.as_str())]);
        Ok(self.send(request).await?.bytes().await?.to_vec())
    }

    /// Does the administrator allow downloads for this account? (`Policy.EnableContentDownloading`)
    pub async fn can_download(&self) -> Result<bool, JellyfinError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Policy {
            #[serde(default = "yes")]
            enable_content_downloading: bool,
        }
        fn yes() -> bool {
            true
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Me {
            policy: Option<Policy>,
        }
        let me: Me = self.get_json("/Users/Me", &[]).await?;
        Ok(me.policy.is_none_or(|p| p.enable_content_downloading))
    }

    /// The signed-in user (name and tag of their profile picture).
    pub async fn current_user(&self) -> Result<CurrentUser, JellyfinError> {
        let user_id = self.user_id()?;
        self.get_json(&format!("/Users/{user_id}"), &[]).await
    }

    /// Address of a user's profile picture (with its tag, to refresh the cache).
    pub fn user_image_url(&self, user_id: &str, tag: &str, max_height: u32) -> String {
        let tag: String = tag
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_')
            .collect();
        format!(
            "{}/Users/{user_id}/Images/Primary?maxHeight={max_height}&quality=90&tag={tag}",
            self.server_url()
        )
    }

    /// Address of the picture of a person (actor or director).
    pub fn person_image_url(&self, person_id: &str, max_height: u32) -> String {
        format!(
            "{}/Items/{person_id}/Images/Primary?maxHeight={max_height}&quality=90",
            self.server_url()
        )
    }

    /// Address of the original file (Direct Play: no conversion by the server). `source_id`: the version to play,
    /// the default one if None.
    pub fn stream_url(&self, item_id: &str, source_id: Option<String>) -> String {
        let source = source_id
            .map(|id| clean_id(&id))
            .filter(|id| !id.is_empty())
            .map(|id| format!("&mediaSourceId={id}"))
            .unwrap_or_default();
        format!(
            "{}/Videos/{item_id}/stream?static=true{source}",
            self.server_url()
        )
    }

    /// Address of an audio file (audiobook, music) in direct play.
    pub fn audio_stream_url(&self, item_id: &str) -> String {
        format!("{}/Audio/{item_id}/stream?static=true", self.server_url())
    }

    /// HTTP header to give to the video player so that it is allowed to play.
    pub fn playback_header(&self) -> Result<String, JellyfinError> {
        let session = self.lock_session();
        let token = &session
            .as_ref()
            .ok_or(JellyfinError::NotLoggedIn)?
            .access_token;
        // Then those of a server behind a gate.
        let extra = crate::server_headers::as_player_fields(&self.server_url());
        Ok(format!(
            r#"Authorization: MediaBrowser Token="{token}"{extra}"#
        ))
    }

    /// Subtitles as separate files, which the player must load itself. `source_id`: the version played.
    pub async fn external_subtitles(
        &self,
        item_id: &str,
        source_id: Option<String>,
    ) -> Result<Vec<ExternalSubtitle>, JellyfinError> {
        let user_id = self.user_id()?;
        let item: ItemWithSources = self
            .get_json(
                &format!("/Items/{item_id}"),
                &[("userId", user_id.as_str())],
            )
            .await?;

        let source = match &source_id {
            Some(id) => item.media_sources.iter().find(|s| s.id == *id),
            None => item.media_sources.first(),
        };
        let Some(source) = source else {
            return Ok(Vec::new());
        };
        let subtitles = source
            .media_streams
            .iter()
            .filter(|s| s.kind == "Subtitle" && s.is_external)
            .map(|s| {
                // Jellyfin calls the SRT format "subrip".
                let format = match s.codec.as_deref() {
                    Some("subrip") | None => "srt",
                    Some(codec) => codec,
                };
                ExternalSubtitle {
                    url: format!(
                        "{}/Videos/{item_id}/{}/Subtitles/{}/Stream.{format}",
                        self.server_url(),
                        source.id,
                        s.index
                    ),
                    title: s.display_title.clone().unwrap_or_else(|| "External".into()),
                    language: s.language.clone(),
                    path: s.path.clone().filter(|p| !p.is_empty()),
                }
            })
            .collect();
        Ok(subtitles)
    }

    // ── Playback tracking (to resume where we stopped) ──

    pub async fn report_playback_start(
        &self,
        target: PlaybackTarget,
        position_ticks: i64,
    ) -> Result<(), JellyfinError> {
        self.post("/Sessions/Playing", report_body(&target, position_ticks))
            .await
    }

    pub async fn report_playback_progress(
        &self,
        target: PlaybackTarget,
        position_ticks: i64,
        is_paused: bool,
    ) -> Result<(), JellyfinError> {
        let mut body = report_body(&target, position_ticks);
        body["IsPaused"] = is_paused.into();
        self.post("/Sessions/Playing/Progress", body).await
    }

    pub async fn report_playback_stopped(
        &self,
        target: PlaybackTarget,
        position_ticks: i64,
    ) -> Result<(), JellyfinError> {
        self.post(
            "/Sessions/Playing/Stopped",
            report_body(&target, position_ticks),
        )
        .await
    }

    /// Marks a movie or episode as watched.
    pub async fn mark_as_played(&self, item_id: &str) -> Result<(), JellyfinError> {
        let user_id = self.user_id()?;
        let path = format!("/UserPlayedItems/{item_id}?userId={user_id}");
        self.post(&path, serde_json::json!({})).await
    }

    /// Marks a movie or episode as unwatched.
    pub async fn mark_as_unplayed(&self, item_id: &str) -> Result<(), JellyfinError> {
        let user_id = self.user_id()?;
        let path = format!("/UserPlayedItems/{item_id}?userId={user_id}");
        self.delete(&path).await
    }

    /// Adds an item to the user's favourites.
    pub async fn mark_as_favorite(&self, item_id: &str) -> Result<(), JellyfinError> {
        let user_id = self.user_id()?;
        let path = format!("/UserFavoriteItems/{item_id}?userId={user_id}");
        self.post(&path, serde_json::json!({})).await
    }

    /// Removes an item from the user's favourites.
    pub async fn unmark_as_favorite(&self, item_id: &str) -> Result<(), JellyfinError> {
        let user_id = self.user_id()?;
        let path = format!("/UserFavoriteItems/{item_id}?userId={user_id}");
        self.delete(&path).await
    }
}

/// Letters, digits, "-" and "_" only: this identifier goes into an address.
fn clean_id(id: &str) -> String {
    id.chars()
        .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_'))
        .collect()
}

/// What the three reports have in common.
fn report_body(target: &PlaybackTarget, position_ticks: i64) -> serde_json::Value {
    let mut body = serde_json::json!({
        "ItemId": target.item_id,
        "PositionTicks": position_ticks,
        "PlayMethod": target.method,
        "CanSeek": true,
    });
    // Absent rather than null: the server then takes the default file.
    if let Some(id) = &target.source_id {
        body["MediaSourceId"] = id.as_str().into();
    }
    if let Some(id) = &target.session_id {
        body["PlaySessionId"] = id.as_str().into();
    }
    body
}
