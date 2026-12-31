//! Playlists (a list in an order, made by a user) and collections (films that belong together, shared by everyone).

use super::*;

const LIST_FIELDS: &str = "Overview,Genres,DateCreated,SortName,PremiereDate,Width,Height,PrimaryImageAspectRatio,ImageBlurHashes,ParentId,SeriesName,SeriesId,SeasonId,SeasonName,IndexNumber,ParentIndexNumber,Type,UserData";

/// An item in a playlist. The entry has its own identifier, to remove it or to move it.
#[derive(Debug, Clone, Deserialize, uniffi::Record)]
pub struct PlaylistEntry {
    #[serde(flatten)]
    pub item: Movie,
    #[serde(rename = "PlaylistItemId", default)]
    pub entry_id: String,
}

/// Rights of the account on what is common to every user.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct ListRights {
    pub collections: bool,
    /// Pictures of the items, playlists included: the server only lets the administrators change them.
    pub pictures: bool,
    /// Looking for subtitles on the web, and adding them to a video.
    #[uniffi(default = false)]
    pub subtitles: bool,
}

fn not_empty(name: &str) -> Result<&str, JellyfinError> {
    let name = name.trim();
    if name.is_empty() {
        return Err(JellyfinError::InvalidInput("empty name".into()));
    }
    Ok(name)
}

#[uniffi::export(async_runtime = "tokio")]
impl JellyfinClient {
    /// Playlists the user can see: their own, and those shared with them.
    pub async fn playlists(&self) -> Result<Vec<Movie>, JellyfinError> {
        self.all_of_type("Playlist").await
    }

    pub async fn collections(&self) -> Result<Vec<Movie>, JellyfinError> {
        self.all_of_type("BoxSet").await
    }

    /// Content of a playlist, in its order. `limit`: only the first ones (for its picture).
    pub async fn playlist_entries(
        &self,
        playlist_id: String,
        limit: Option<u32>,
    ) -> Result<Vec<PlaylistEntry>, JellyfinError> {
        let user_id = self.user_id()?;
        let limit = limit.map(|n| n.to_string());
        let mut query = vec![("userId", user_id.as_str()), ("fields", LIST_FIELDS)];
        if let Some(limit) = &limit {
            query.push(("limit", limit));
        }
        let response: ItemsResponse<PlaylistEntry> = self
            .get_json(&format!("/Playlists/{playlist_id}/Items"), &query)
            .await?;
        Ok(response.items)
    }

    /// May the user change this playlist? (its owner, or someone the owner allowed)
    pub async fn can_edit_playlist(&self, playlist_id: String) -> Result<bool, JellyfinError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Permission {
            #[serde(default)]
            can_edit: bool,
        }
        let user_id = self.user_id()?;
        let url = self.url(&format!("/Playlists/{playlist_id}/Users/{user_id}"));
        let response = self
            .http()?
            .get(&url)
            .headers(crate::server_headers::for_url(&url))
            .header("Authorization", self.auth_header())
            .send()
            .await?;
        let status = response.status();
        match status.as_u16() {
            200..=299 => Ok(response.json::<Permission>().await?.can_edit),
            403 => Ok(false),
            // "User permissions not found": a public playlist of someone else. "Playlist not found": deleted since.
            // Without these texts, the server is too old to know the question: the attempt will tell.
            404 => {
                let reason = response.text().await?.to_lowercase();
                Ok(!reason.contains("permission") && !reason.contains("playlist not found"))
            }
            _ => Err(JellyfinError::from_status(status, "playlist".into())),
        }
    }

    /// Creates a private playlist with these items (a series or an album adds everything it contains). Returns its
    /// identifier.
    pub async fn create_playlist(
        &self,
        name: String,
        item_ids: Vec<String>,
    ) -> Result<String, JellyfinError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Created {
            id: String,
        }
        let body = serde_json::json!({
            "Name": not_empty(&name)?,
            "Ids": item_ids,
            "UserId": self.user_id()?,
            "Users": [],
            "IsPublic": false,
        });
        let request = self.http()?.post(self.url("/Playlists")).json(&body);
        let created: Created = self.send(request).await?.json().await?;
        Ok(created.id)
    }

    /// Adds items at the end of a playlist.
    pub async fn add_to_playlist(
        &self,
        playlist_id: String,
        item_ids: Vec<String>,
    ) -> Result<(), JellyfinError> {
        let user_id = self.user_id()?;
        let request = self
            .http()?
            .post(self.url(&format!("/Playlists/{playlist_id}/Items")))
            .query(&[("ids", item_ids.join(",").as_str()), ("userId", &user_id)]);
        self.send(request).await?;
        Ok(())
    }

    /// Removes entries (`PlaylistEntry::entry_id`) from a playlist. The items themselves are not touched.
    pub async fn remove_from_playlist(
        &self,
        playlist_id: String,
        entry_ids: Vec<String>,
    ) -> Result<(), JellyfinError> {
        let request = self
            .http()?
            .delete(self.url(&format!("/Playlists/{playlist_id}/Items")))
            .query(&[("entryIds", entry_ids.join(","))]);
        self.send(request).await?;
        Ok(())
    }

    /// Moves an entry. `new_index`: its place once moved (0: first).
    pub async fn move_in_playlist(
        &self,
        playlist_id: String,
        entry_id: String,
        new_index: u32,
    ) -> Result<(), JellyfinError> {
        let path = format!("/Playlists/{playlist_id}/Items/{entry_id}/Move/{new_index}");
        self.send(self.http()?.post(self.url(&path))).await?;
        Ok(())
    }

    pub async fn rename_playlist(
        &self,
        playlist_id: String,
        name: String,
    ) -> Result<(), JellyfinError> {
        let body = serde_json::json!({ "Name": not_empty(&name)? });
        self.post(&format!("/Playlists/{playlist_id}"), body).await
    }

    /// Deletes a playlist (not what it contains).
    pub async fn delete_playlist(&self, playlist_id: String) -> Result<(), JellyfinError> {
        // The server has one address to delete anything, films and their files included: we make sure that this is a
        // playlist first.
        let item = self.item_details(playlist_id.clone()).await?;
        if item.item_type.as_deref() != Some("Playlist") {
            return Err(JellyfinError::InvalidInput("not a playlist".into()));
        }
        match self.delete(&format!("/Items/{playlist_id}")).await {
            // The server answers 401 when the user may not delete this item: the session itself is fine (it has just
            // been used), the app must not sign out.
            Err(JellyfinError::Unauthorized) => Err(JellyfinError::Forbidden("playlist".into())),
            other => other,
        }
    }

    /// What this account may change on the server, besides its own playlists.
    pub async fn list_rights(&self) -> Result<ListRights, JellyfinError> {
        #[derive(Deserialize, Default)]
        #[serde(rename_all = "PascalCase", default)]
        struct Policy {
            is_administrator: bool,
            enable_collection_management: bool,
            enable_subtitle_management: bool,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Me {
            #[serde(default)]
            policy: Policy,
        }
        let policy = self.get_json::<Me>("/Users/Me", &[]).await?.policy;
        Ok(ListRights {
            collections: policy.is_administrator || policy.enable_collection_management,
            pictures: policy.is_administrator,
            subtitles: policy.is_administrator || policy.enable_subtitle_management,
        })
    }

    /// Replaces the picture of a playlist, for everyone (administrators only). `jpeg_base64`: the server reads the
    /// picture in this form.
    pub async fn set_playlist_picture(
        &self,
        playlist_id: String,
        jpeg_base64: String,
    ) -> Result<(), JellyfinError> {
        let request = self
            .http()?
            .post(self.url(&format!("/Items/{playlist_id}/Images/Primary")))
            .header("Content-Type", "image/jpeg")
            .body(jpeg_base64);
        self.send(request).await?;
        Ok(())
    }

    /// Back to the picture made by the server (administrators only).
    pub async fn remove_playlist_picture(&self, playlist_id: String) -> Result<(), JellyfinError> {
        self.delete(&format!("/Items/{playlist_id}/Images/Primary"))
            .await?;
        // The server only makes a new one when asked. This app does without it: a failure changes nothing here.
        let request = self
            .http()?
            .post(self.url(&format!("/Items/{playlist_id}/Refresh")))
            .query(&[("imageRefreshMode", "Default")]);
        let _ = self.send(request).await;
        Ok(())
    }

    /// Creates a collection with these items. Returns its identifier.
    pub async fn create_collection(
        &self,
        name: String,
        item_ids: Vec<String>,
    ) -> Result<String, JellyfinError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Created {
            id: String,
        }
        let request = self.http()?.post(self.url("/Collections")).query(&[
            ("name", not_empty(&name)?),
            ("ids", item_ids.join(",").as_str()),
        ]);
        let created: Created = self.send(request).await?.json().await?;
        Ok(created.id)
    }

    pub async fn add_to_collection(
        &self,
        collection_id: String,
        item_ids: Vec<String>,
    ) -> Result<(), JellyfinError> {
        let request = self
            .http()?
            .post(self.url(&format!("/Collections/{collection_id}/Items")))
            .query(&[("ids", item_ids.join(","))]);
        self.send(request).await?;
        Ok(())
    }

    /// Takes items out of a collection. The items themselves are not touched.
    pub async fn remove_from_collection(
        &self,
        collection_id: String,
        item_ids: Vec<String>,
    ) -> Result<(), JellyfinError> {
        let request = self
            .http()?
            .delete(self.url(&format!("/Collections/{collection_id}/Items")))
            .query(&[("ids", item_ids.join(","))]);
        self.send(request).await?;
        Ok(())
    }
}

impl JellyfinClient {
    async fn all_of_type(&self, item_type: &str) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let response: ItemsResponse<Movie> = self
            .get_json(
                "/Items",
                &[
                    ("userId", user_id.as_str()),
                    ("includeItemTypes", item_type),
                    ("recursive", "true"),
                    ("sortBy", "SortName"),
                    ("sortOrder", "Ascending"),
                    (
                        "fields",
                        "SortName,PrimaryImageAspectRatio,ImageBlurHashes,Type",
                    ),
                ],
            )
            .await?;
        Ok(response.items)
    }
}
