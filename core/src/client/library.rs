use super::*;

// Libraries, items, home and their disk cache.
#[uniffi::export(async_runtime = "tokio")]
impl JellyfinClient {
    /// List of all movies, sorted by name.
    pub async fn movies(&self) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let response: ItemsResponse<Movie> = self
            .get_json(
                "/Items",
                &[
                    ("userId", user_id.as_str()),
                    ("includeItemTypes", "Movie"),
                    ("recursive", "true"),
                    ("sortBy", "SortName"),
                    (
                        "fields",
                        "Overview,Genres,DateCreated,SortName,CriticRating,PremiereDate,Width,Height,PrimaryImageAspectRatio,ImageBlurHashes,ParentId",
                    ),
                ],
            )
            .await?;
        self.cache_write("movies", &response.items);
        Ok(response.items)
    }

    /// List of the user's libraries (Movies, Series, Collections...).
    /// On a failure (server not answering…), returns the cached libraries; a refused session is passed on.
    pub async fn user_views(&self) -> Result<Vec<UserView>, JellyfinError> {
        let user_id = self.user_id()?;
        let query = [
            ("userId", user_id.as_str()),
            ("fields", "PrimaryImageAspectRatio,ImageBlurHashes,ParentId"),
        ];

        match self
            .get_json::<ItemsResponse<UserView>>("/UserViews", &query)
            .await
        {
            Ok(res) => {
                self.store_views(&res.items);
                Ok(res.items)
            }
            Err(JellyfinError::Unauthorized) => Err(JellyfinError::Unauthorized),
            Err(err) => {
                let cached = self.cached_views();
                if !cached.is_empty() {
                    Ok(cached)
                } else {
                    Err(err)
                }
            }
        }
    }

    /// Paged request for the items of a library with sorting and paging.
    pub async fn library_items(
        &self,
        parent_id: Option<String>,
        start_index: u32,
        limit: u32,
        sort_by: Option<String>,
        sort_order: Option<String>,
        include_item_types: Option<String>,
    ) -> Result<LibraryPage, JellyfinError> {
        let user_id = self.user_id()?;
        let start_index_str = start_index.to_string();
        let limit_str = limit.to_string();
        let sort_by_val = sort_by.unwrap_or_else(|| "SortName".to_string());
        let sort_order_val = sort_order.unwrap_or_else(|| "Ascending".to_string());

        let mut query = vec![
            ("userId", user_id.as_str()),
            ("startIndex", start_index_str.as_str()),
            ("limit", limit_str.as_str()),
            ("sortBy", sort_by_val.as_str()),
            ("sortOrder", sort_order_val.as_str()),
            (
                "fields",
                "Overview,Genres,DateCreated,SortName,CriticRating,PremiereDate,Width,Height,PrimaryImageAspectRatio,ImageBlurHashes,ParentId,SeriesName,SeriesId,SeasonId,SeasonName,IndexNumber,ParentIndexNumber,Type,UserData",
            ),
        ];

        if let Some(pid) = parent_id.as_deref().filter(|s| !s.is_empty()) {
            query.push(("parentId", pid));
        }

        // With a precise type: recursive search of that type (series, movies).
        // Without a type (audiobooks, music, folders…): only the first level, hence the
        // items that group the others, not their individual content.
        match include_item_types.as_deref().filter(|s| !s.is_empty()) {
            Some(types) => {
                query.push(("includeItemTypes", types));
                query.push(("recursive", "true"));
            }
            None => query.push(("recursive", "false")),
        }

        match self
            .get_json::<ItemsResponse<Movie>>("/Items", &query)
            .await
        {
            Ok(response) => {
                let total = response
                    .total_record_count
                    .unwrap_or(response.items.len() as u32);

                Ok(LibraryPage {
                    items: response.items,
                    total_record_count: total,
                    start_index,
                })
            }
            // Offline: the app already shows the latest complete list (`cached_library_items`).
            Err(err) => Err(err),
        }
    }

    /// Films of a library (None: of all of them) that are in HDR or Dolby Vision. The server has no filter for this: it
    /// describes the picture of each film, at least in 720p.
    pub async fn hdr_movie_ids(
        &self,
        parent_id: Option<String>,
    ) -> Result<Vec<String>, JellyfinError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Item {
            id: String,
            media_sources: Option<Vec<Source>>,
        }
        /// Each file of the film: only one of them may be in HDR.
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Source {
            media_streams: Option<Vec<Stream>>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Stream {
            #[serde(rename = "Type", default)]
            kind: String,
            video_range: Option<String>,
        }
        const PAGE: usize = 200;
        let user_id = self.user_id()?;
        let limit = PAGE.to_string();
        let mut found = Vec::new();
        let mut start = 0;
        loop {
            let start_index = start.to_string();
            let mut query = vec![
                ("userId", user_id.as_str()),
                ("includeItemTypes", "Movie"),
                ("recursive", "true"),
                ("minWidth", "1200"),
                ("fields", "MediaSources"),
                ("sortBy", "SortName"),
                ("startIndex", start_index.as_str()),
                ("limit", limit.as_str()),
                ("enableImages", "false"),
                ("enableUserData", "false"),
            ];
            if let Some(id) = parent_id.as_deref().filter(|s| !s.is_empty()) {
                query.push(("parentId", id));
            }
            let page: ItemsResponse<Item> = self.get_json("/Items", &query).await?;
            let received = page.items.len();
            found.extend(
                page.items
                    .into_iter()
                    .filter(|item| {
                        let sources = item.media_sources.iter().flatten();
                        let mut streams =
                            sources.filter_map(|s| s.media_streams.as_ref()).flatten();
                        streams
                            .any(|s| s.kind == "Video" && s.video_range.as_deref() == Some("HDR"))
                    })
                    .map(|item| item.id),
            );
            start += received;
            if received < PAGE {
                return Ok(found);
            }
        }
    }

    /// Search across all of the user's libraries (movies, series, episodes, audiobooks, music,
    /// collections). The server does the sorting: we only download the best `limit` results.
    pub async fn search(&self, term: String, limit: u32) -> Result<Vec<Movie>, JellyfinError> {
        const TYPES: &str =
            "Movie,Series,Episode,AudioBook,Audio,MusicAlbum,MusicArtist,BoxSet,Playlist";
        self.find(&term, None, TYPES, limit).await
    }

    /// The same in one library. Without a library: the collections and the playlists, which belong to none.
    pub async fn search_library(
        &self,
        term: String,
        library: Option<UserView>,
        limit: u32,
    ) -> Result<Vec<Movie>, JellyfinError> {
        let (parent, types) = match &library {
            Some(view) => (
                Some(view.id.as_str()),
                searched_types(view.collection_type.as_deref()),
            ),
            None => (None, "BoxSet,Playlist"),
        };
        self.find(&term, parent, types, limit).await
    }

    /// Files of an item, the one played by default first (the server's order).
    pub async fn media_versions(
        &self,
        item_id: String,
    ) -> Result<Vec<MediaVersion>, JellyfinError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Item {
            #[serde(default)]
            media_sources: Vec<ServerSource>,
        }
        let user_id = self.user_id()?;
        let response: ItemsResponse<Item> = self
            .get_json(
                "/Items",
                &[
                    ("userId", user_id.as_str()),
                    ("ids", item_id.as_str()),
                    ("fields", "MediaSources"),
                ],
            )
            .await?;
        let item = response
            .items
            .into_iter()
            .next()
            .ok_or(JellyfinError::NotFound(item_id))?;
        Ok(item
            .media_sources
            .into_iter()
            .map(MediaVersion::from)
            .collect())
    }

    /// Technical description of the default file of an item: container, video, audio and subtitle tracks.
    pub async fn media_info(&self, item_id: String) -> Result<MediaInfo, JellyfinError> {
        self.media_versions(item_id.clone())
            .await?
            .into_iter()
            .next()
            .map(|version| version.info)
            .ok_or(JellyfinError::NotFound(item_id))
    }

    /// Movies, series and audiobooks from the user's libraries in which a person (actor,
    /// director…) appears, most recent first.
    pub async fn items_with_person(&self, person_id: String) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let response: ItemsResponse<Movie> = self
            .get_json(
                "/Items",
                &[
                    ("userId", user_id.as_str()),
                    ("personIds", person_id.as_str()),
                    ("recursive", "true"),
                    ("includeItemTypes", "Movie,Series,AudioBook,MusicVideo"),
                    ("sortBy", "PremiereDate,ProductionYear,SortName"),
                    ("sortOrder", "Descending"),
                    ("limit", "200"),
                    (
                        "fields",
                        "Overview,Genres,DateCreated,SortName,PremiereDate,PrimaryImageAspectRatio,ImageBlurHashes,ParentId,Type,UserData",
                    ),
                ],
            )
            .await?;
        Ok(response.items)
    }

    /// Items of the user's libraries that look like this one (same genres, people, studios…), closest first.
    pub async fn similar_items(
        &self,
        item_id: String,
        limit: u32,
    ) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let limit = limit.clamp(1, 50).to_string();
        let response: ItemsResponse<Movie> = self
            .get_json(
                &format!("/Items/{item_id}/Similar"),
                &[
                    ("userId", user_id.as_str()),
                    ("limit", limit.as_str()),
                    (
                        "fields",
                        "Overview,Genres,DateCreated,SortName,PremiereDate,PrimaryImageAspectRatio,ImageBlurHashes,ParentId,Type,UserData",
                    ),
                ],
            )
            .await?;
        Ok(response
            .items
            .into_iter()
            .filter(|i| i.id != item_id)
            .collect())
    }

    /// Trailers and bonuses of an item. The three requests are independent: what one of them misses does not hide
    /// the others, and most items have none of all this.
    pub async fn item_extras(&self, item_id: String) -> Result<ItemExtras, JellyfinError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Link {
            url: Option<String>,
            name: Option<String>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Item {
            #[serde(default)]
            remote_trailers: Option<Vec<Link>>,
        }
        let user_id = self.user_id()?;
        let user = [("userId", user_id.as_str())];
        let trailers_path = format!("/Items/{item_id}/LocalTrailers");
        let features_path = format!("/Items/{item_id}/SpecialFeatures");
        let links_query = [
            ("userId", user_id.as_str()),
            ("ids", item_id.as_str()),
            ("fields", "RemoteTrailers"),
        ];
        let (trailers, features, links) = tokio::join!(
            self.get_json::<Vec<ItemExtra>>(&trailers_path, &user),
            self.get_json::<Vec<ItemExtra>>(&features_path, &user),
            self.get_json::<ItemsResponse<Item>>("/Items", &links_query),
        );
        // A refused session is passed on, whichever request met it (pitfall 1).
        let errors = [
            trailers.as_ref().err(),
            features.as_ref().err(),
            links.as_ref().err(),
        ];
        if errors
            .iter()
            .flatten()
            .any(|e| matches!(e, JellyfinError::Unauthorized))
        {
            return Err(JellyfinError::Unauthorized);
        }
        let is_complete = errors.iter().all(Option::is_none);
        let trailer_links = links
            .ok()
            .and_then(|r| r.items.into_iter().next())
            .and_then(|i| i.remote_trailers)
            .unwrap_or_default()
            .into_iter()
            .filter_map(|link| {
                // Web pages only: the address is given to the browser, it must not open anything else.
                let url = link.url.filter(|u| is_web_address(u))?;
                Some(TrailerLink {
                    url,
                    name: link.name.filter(|n| !n.trim().is_empty()),
                })
            })
            .collect();
        Ok(ItemExtras {
            trailers: trailers.unwrap_or_default(),
            trailer_links,
            features: features.unwrap_or_default(),
            is_complete,
        })
    }

    /// Most recent albums of an artist (at most 5): one of them lends its cover to an artist without a picture.
    /// `include_appearances`: the albums of others on which the artist plays too (compilations, guests).
    pub async fn artist_albums(
        &self,
        artist_id: String,
        include_appearances: bool,
    ) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let filter = if include_appearances {
            "artistIds"
        } else {
            "albumArtistIds"
        };
        let response: ItemsResponse<Movie> = self
            .get_json(
                "/Items",
                &[
                    ("userId", user_id.as_str()),
                    (filter, artist_id.as_str()),
                    ("includeItemTypes", "MusicAlbum"),
                    ("recursive", "true"),
                    ("limit", "5"),
                    ("enableTotalRecordCount", "false"),
                    ("sortBy", "PremiereDate,SortName"),
                    ("sortOrder", "Descending"),
                    ("fields", "ImageBlurHashes,Type"),
                ],
            )
            .await?;
        Ok(response.items)
    }

    /// Chapters of an item as known by the server (empty if it has none).
    pub async fn chapters(&self, item_id: String) -> Result<Vec<ItemChapter>, JellyfinError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Item {
            #[serde(default)]
            chapters: Option<Vec<ItemChapter>>,
        }
        let user_id = self.user_id()?;
        let response: ItemsResponse<Item> = self
            .get_json(
                "/Items",
                &[
                    ("userId", user_id.as_str()),
                    ("ids", item_id.as_str()),
                    ("fields", "Chapters"),
                ],
            )
            .await?;
        Ok(response
            .items
            .into_iter()
            .next()
            .and_then(|i| i.chapters)
            .unwrap_or_default())
    }

    /// Full record of an item (with the cast, absent from the lists to keep them light).
    pub async fn item_details(&self, item_id: String) -> Result<Movie, JellyfinError> {
        let user_id = self.user_id()?;
        let response: ItemsResponse<Movie> = self
            .get_json(
                "/Items",
                &[
                    ("userId", user_id.as_str()),
                    ("ids", item_id.as_str()),
                    (
                        "fields",
                        "Overview,Genres,DateCreated,SortName,People,CriticRating,PremiereDate,Width,Height,PrimaryImageAspectRatio,ImageBlurHashes,ParentId,SeriesName,SeriesId,SeasonId,SeasonName,IndexNumber,ParentIndexNumber,Type,UserData",
                    ),
                ],
            )
            .await?;
        response
            .items
            .into_iter()
            .next()
            .ok_or(JellyfinError::NotFound(item_id))
    }

    /// May this account delete this item from the server, with its files?
    pub async fn can_delete(&self, item_id: String) -> Result<bool, JellyfinError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Right {
            #[serde(default)]
            can_delete: bool,
            #[serde(rename = "Type")]
            item_type: Option<String>,
        }
        let user_id = self.user_id()?;
        let query = [
            ("userId", user_id.as_str()),
            ("ids", item_id.as_str()),
            ("fields", "CanDelete"),
            ("enableImages", "false"),
        ];
        let found = self
            .get_json::<ItemsResponse<Right>>("/Items", &query)
            .await?
            .items;
        Ok(found
            .first()
            .is_some_and(|item| item.can_delete && is_deletable(item.item_type.as_deref())))
    }

    /// Deletes an item from the server, with its files, for everyone. For good.
    pub async fn delete_item(&self, item_id: String) -> Result<(), JellyfinError> {
        // The server would delete a whole library as well, or what a person, a studio or a genre groups.
        let item = self.item_details(item_id.clone()).await?;
        if item.id != item_id || !is_deletable(item.item_type.as_deref()) {
            return Err(JellyfinError::InvalidInput(
                "not a film, a series or a book".into(),
            ));
        }
        match self.delete(&format!("/Items/{item_id}")).await {
            // The server answers 401 when the user may not delete this item: the session itself is fine (it has just
            // been used), the app must not sign out.
            Err(JellyfinError::Unauthorized) => Err(JellyfinError::Forbidden("item".into())),
            other => other,
        }
    }

    /// Latest known seasons of a series (empty if none). Read from disk, no network.
    pub async fn cached_seasons(&self, series_id: String) -> Vec<Movie> {
        self.cache_read(&format!("seasons_{series_id}"))
            .unwrap_or_default()
    }

    /// Latest known episodes of a season (empty if none). Read from disk, no network.
    pub async fn cached_episodes(&self, series_id: String, season_id: String) -> Vec<Movie> {
        self.cache_read(&format!("episodes_{series_id}_{season_id}"))
            .unwrap_or_default()
    }

    /// List of the seasons of a series.
    pub async fn seasons(&self, series_id: String) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let path = format!("/Shows/{series_id}/Seasons");
        let cache_key = format!("seasons_{series_id}");
        let query = [
            ("userId", user_id.as_str()),
            (
                "fields",
                "Overview,Genres,DateCreated,SortName,CriticRating,PremiereDate,Width,Height,PrimaryImageAspectRatio,ImageBlurHashes,ParentId,SeriesName,SeriesId,IndexNumber,Type,UserData",
            ),
        ];

        match self.get_json::<ItemsResponse<Movie>>(&path, &query).await {
            Ok(response) => {
                self.cache_write(&cache_key, &response.items);
                Ok(response.items)
            }
            Err(err) => self.saved_copy(&cache_key, err),
        }
    }

    /// All the episodes of a series, in order (used to choose what to play with one click on the series).
    pub async fn series_episodes(&self, series_id: String) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let path = format!("/Shows/{series_id}/Episodes");
        let response: ItemsResponse<Movie> = self
            .get_json(
                &path,
                &[
                    ("userId", user_id.as_str()),
                    (
                        "fields",
                        "SeriesName,SeriesId,SeasonId,SeasonName,IndexNumber,ParentIndexNumber,Type,UserData,RunTimeTicks,PrimaryImageAspectRatio,ImageBlurHashes,ParentId",
                    ),
                ],
            )
            .await?;
        Ok(response.items)
    }

    /// List of the episodes of a specific season.
    pub async fn episodes(
        &self,
        series_id: String,
        season_id: String,
    ) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let path = format!("/Shows/{series_id}/Episodes");
        let cache_key = format!("episodes_{series_id}_{season_id}");
        let query = [
            ("userId", user_id.as_str()),
            ("seasonId", season_id.as_str()),
            (
                "fields",
                "Overview,Genres,DateCreated,SortName,CriticRating,PremiereDate,Width,Height,PrimaryImageAspectRatio,ImageBlurHashes,ParentId,SeriesName,SeriesId,SeasonId,SeasonName,IndexNumber,ParentIndexNumber,Type,UserData",
            ),
        ];

        match self.get_json::<ItemsResponse<Movie>>(&path, &query).await {
            Ok(response) => {
                self.cache_write(&cache_key, &response.items);
                Ok(response.items)
            }
            Err(err) => self.saved_copy(&cache_key, err),
        }
    }

    /// Latest additions of a library ("Recently added in …" row of the home). The server groups
    /// the episodes by series. Keeps a copy for the next immediate display and for offline mode.
    pub async fn latest_in_library(
        &self,
        parent_id: String,
        limit: u32,
    ) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let limit = limit.clamp(1, 50).to_string();
        let cache_key = format!("latest_{parent_id}");
        match self
            .get_json::<ItemsOrList>(
                "/Items/Latest",
                &[
                    ("userId", user_id.as_str()),
                    ("parentId", parent_id.as_str()),
                    ("limit", limit.as_str()),
                    ("groupItems", "true"),
                    (
                        "fields",
                        "Overview,Genres,DateCreated,SortName,PremiereDate,SeriesName,SeriesId,IndexNumber,ParentIndexNumber,PrimaryImageAspectRatio,ImageBlurHashes,ParentId,UserData",
                    ),
                ],
            )
            .await
        {
            Ok(res) => {
                let items = res.into_vec();
                self.cache_write(&cache_key, &items);
                Ok(items)
            }
            Err(err) => self.saved_copy(&cache_key, err),
        }
    }

    /// Latest copy of the latest additions of a library (disk read, no network).
    pub async fn cached_latest_in_library(&self, parent_id: String) -> Vec<Movie> {
        self.cache_read(&format!("latest_{parent_id}"))
            .unwrap_or_default()
    }

    /// Home: movies and series in progress (/UserItems/Resume),
    /// up next (/Shows/NextUp) and latest additions (/Items/Latest).
    pub async fn home(&self) -> Result<Home, JellyfinError> {
        let user_id = self.user_id()?;
        let fields = "Overview,Genres,DateCreated,SortName,CriticRating,PremiereDate,SeriesName,SeriesId,SeasonId,SeasonName,IndexNumber,ParentIndexNumber,Width,Height,PrimaryImageAspectRatio,ImageBlurHashes,ParentId";

        let resume_query = [
            ("userId", user_id.as_str()),
            ("limit", "20"),
            ("fields", fields),
            ("enableImages", "true"),
        ];

        // A series left for more than a year is no longer being watched: as on the pages of Jellyfin.
        let a_year_ago = crate::dates::format_iso8601_utc(unix_now() - 365 * 24 * 3600);
        let next_up_query = [
            ("userId", user_id.as_str()),
            ("limit", "20"),
            ("fields", fields),
            ("enableImages", "true"),
            ("nextUpDateCutoff", a_year_ago.as_str()),
        ];
        // The server does not say when a series was last watched: its last episodes do.
        let watched_query = [
            ("userId", user_id.as_str()),
            ("includeItemTypes", "Episode"),
            ("recursive", "true"),
            ("filters", "IsPlayed"),
            ("sortBy", "DatePlayed"),
            ("sortOrder", "Descending"),
            ("limit", "100"),
            ("enableImages", "false"),
            ("enableTotalRecordCount", "false"),
        ];

        let latest_query = [
            ("userId", user_id.as_str()),
            ("limit", "20"),
            ("fields", fields),
            ("enableImages", "true"),
        ];

        // 1. Resume (/UserItems/Resume with fallback to /Items?filters=IsResumable only on NotFound)
        let resume_fut = async {
            match self
                .get_json::<ItemsOrList>("/UserItems/Resume", &resume_query)
                .await
            {
                Ok(res) => Ok(res.into_vec()),
                Err(JellyfinError::NotFound(_)) => {
                    let fallback_query = [
                        ("userId", user_id.as_str()),
                        ("includeItemTypes", "Movie,Episode"),
                        ("recursive", "true"),
                        ("filters", "IsResumable"),
                        ("sortBy", "DatePlayed"),
                        ("sortOrder", "Descending"),
                        ("limit", "20"),
                        ("fields", fields),
                    ];
                    self.get_json::<ItemsResponse>("/Items", &fallback_query)
                        .await
                        .map(|r| r.items)
                }
                Err(err) => Err(err),
            }
        };

        // 2. Next Up (/Shows/NextUp, returns an empty list on 404, propagates network/auth errors)
        let next_up_fut = async {
            match self
                .get_json::<ItemsOrList>("/Shows/NextUp", &next_up_query)
                .await
            {
                Ok(res) => Ok(res.into_vec()),
                Err(JellyfinError::NotFound(_)) => Ok(Vec::new()),
                Err(err) => Err(err),
            }
        };

        // 3. Latest (/Items/Latest with fallback to /Items?sortBy=DateCreated only on NotFound)
        let latest_fut = async {
            match self
                .get_json::<ItemsOrList>("/Items/Latest", &latest_query)
                .await
            {
                Ok(res) => Ok(res.into_vec()),
                Err(JellyfinError::NotFound(_)) => {
                    let fallback_query = [
                        ("userId", user_id.as_str()),
                        ("includeItemTypes", "Movie,Episode"),
                        ("recursive", "true"),
                        ("sortBy", "DateCreated"),
                        ("sortOrder", "Descending"),
                        ("limit", "20"),
                        ("fields", fields),
                    ];
                    self.get_json::<ItemsResponse>("/Items", &fallback_query)
                        .await
                        .map(|r| r.items)
                }
                Err(err) => Err(err),
            }
        };

        // 4. Only to put the next episodes at their place: without it, they come after the rest.
        let watched_fut = async {
            self.get_json::<ItemsResponse<Movie>>("/Items", &watched_query)
                .await
                .map(|r| r.items)
                .unwrap_or_default()
        };

        let (resume_res, next_up_res, latest_res, watched) =
            tokio::join!(resume_fut, next_up_fut, latest_fut, watched_fut);

        // If one of the requests failed (network, unreachable server, expired auth),
        // propagate the error and DO NOT overwrite the existing valid cache!
        let resume = resumable_only(resume_res?);
        let mut next_up = next_up_res?;
        date_by_series(&mut next_up, &watched);
        let latest = latest_res?;

        let home = Home {
            resume,
            next_up,
            latest,
        };

        self.cache_write("home", &home);
        Ok(home)
    }

    /// The user's favourite movies, series and episodes, most recently added first (/Items?filters=IsFavorite).
    pub async fn favorites(&self) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let query = [
            ("userId", user_id.as_str()),
            ("includeItemTypes", "Movie,Series,Episode"),
            ("recursive", "true"),
            ("filters", "IsFavorite"),
            ("sortBy", "DateCreated"),
            ("sortOrder", "Descending"),
            ("limit", "300"),
            (
                "fields",
                "Overview,Genres,DateCreated,SortName,CriticRating,PremiereDate,SeriesName,SeriesId,SeasonId,SeasonName,IndexNumber,ParentIndexNumber,Width,Height,PrimaryImageAspectRatio,ImageBlurHashes,ParentId,UserData",
            ),
        ];
        let items = self
            .get_json::<ItemsResponse<Movie>>("/Items", &query)
            .await?
            .items;
        self.cache_write("favorites", &items);
        Ok(items)
    }

    // ── Cache: lets the app show right away, before the server answers ──

    /// Latest known home (empty if there is none). Disk read, no network.
    pub async fn cached_home(&self) -> Home {
        let mut home: Home = self.cache_read("home").unwrap_or_default();
        // A copy written by an older version may still hold seasons.
        home.resume = resumable_only(home.resume);
        home
    }

    /// Latest known favourites (empty if there are none). Disk read, no network.
    pub async fn cached_favorites(&self) -> Vec<Movie> {
        self.cache_read("favorites").unwrap_or_default()
    }

    /// Latest known list of movies (empty if there is none). Disk read, no network.
    pub async fn cached_movies(&self) -> Vec<Movie> {
        self.cache_read("movies").unwrap_or_default()
    }

    /// Returns the cached items of a library from local SQLite store without network access (P11).
    pub async fn cached_library_items(&self, parent_id: String) -> Vec<Movie> {
        self.with_profile_store(|store| store.items_in_library(&parent_id).ok())
            .flatten()
            .map(|rows| {
                rows.iter()
                    .filter_map(|json| serde_json::from_str(json).ok())
                    .collect()
            })
            .unwrap_or_default()
    }

    /// Stores the complete library item list in local SQLite using cached connection (P11).
    pub async fn store_library_items(&self, parent_id: String, items: Vec<Movie>) {
        let rows: Vec<(String, String, String)> = items
            .iter()
            .filter_map(|m| {
                serde_json::to_string(m)
                    .ok()
                    .map(|json| (m.id.clone(), m.name.clone(), json))
            })
            .collect();
        let _ = self.with_profile_store(|store| {
            let _ = store.replace_library_items(&parent_id, &rows, unix_now());
        });
    }

    /// Returns the cached user views / libraries from local SQLite without network access.
    pub async fn cached_user_views(&self) -> Vec<UserView> {
        self.cached_views()
    }

    /// Clears the active profile's local cache on disk and releases cached database handles.
    pub fn clear_cache(&self) {
        if let Ok(mut guard) = self.profile_store.lock() {
            *guard = None;
        }
        if let Some(dir) = self.user_cache_dir() {
            let _ = std::fs::remove_dir_all(dir);
        }
    }
}

/// "Continue watching" only keeps what can be resumed. Jellyfin also returns the seasons being watched: their card
/// looked like an episode (series poster and name) but opened a bare list of episodes. Their episodes are already
/// there or in "Up next".
fn resumable_only(mut items: Vec<Movie>) -> Vec<Movie> {
    items.retain(|item| {
        !matches!(
            item.item_type.as_deref(),
            Some("Season" | "Series" | "Folder" | "BoxSet")
        )
    });
    items
}

/// A single title, with what it is made of. Never what groups titles that have nothing else in common. "Folder": a book in
/// several files.
fn is_deletable(item_type: Option<&str>) -> bool {
    matches!(
        item_type,
        Some(
            "Movie"
                | "Series"
                | "Season"
                | "Episode"
                | "Video"
                | "MusicVideo"
                | "AudioBook"
                | "Audio"
                | "MusicAlbum"
                | "Book"
                | "Folder"
        )
    )
}

/// `watched`: episodes already played, the last one first.
fn date_by_series(next_up: &mut [Movie], watched: &[Movie]) {
    for episode in next_up {
        let last = watched
            .iter()
            .find(|seen| seen.series_id.is_some() && seen.series_id == episode.series_id)
            .and_then(|seen| seen.user_data.as_ref()?.last_played_date.clone());
        if let (Some(date), Some(data)) = (last, episode.user_data.as_mut()) {
            data.last_played_date = Some(date);
        }
    }
}

fn is_web_address(url: &str) -> bool {
    reqwest::Url::parse(url).is_ok_and(|u| matches!(u.scheme(), "http" | "https"))
}

/// A file of an item, as the server describes it.
#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct ServerSource {
    #[serde(default)]
    id: String,
    name: Option<String>,
    container: Option<String>,
    size: Option<i64>,
    bitrate: Option<i64>,
    run_time_ticks: Option<i64>,
    #[serde(default)]
    media_streams: Vec<ServerTrack>,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct ServerTrack {
    #[serde(rename = "Type")]
    kind: String,
    index: Option<i32>,
    codec: Option<String>,
    language: Option<String>,
    channels: Option<i32>,
    #[serde(default)]
    is_default: bool,
    #[serde(default)]
    is_external: bool,
    display_title: Option<String>,
    width: Option<i32>,
    height: Option<i32>,
    video_range_type: Option<String>,
    profile: Option<String>,
    channel_layout: Option<String>,
    dv_profile: Option<i32>,
    bit_depth: Option<i32>,
}

/// What to look for in a library of this kind. The artists are only asked for in the music: the server gives them for any
/// library.
fn searched_types(collection_type: Option<&str>) -> &'static str {
    match collection_type
        .unwrap_or_default()
        .to_ascii_lowercase()
        .as_str()
    {
        "movies" => "Movie",
        "tvshows" => "Series,Episode",
        "music" => "MusicAlbum,MusicArtist,Audio",
        "books" => "AudioBook,Book",
        "boxsets" => "BoxSet",
        "playlists" => "Playlist",
        "musicvideos" => "MusicVideo",
        _ => "Movie,Series,Episode,Video,AudioBook,Book,MusicAlbum,Audio",
    }
}

/// What was typed, without the year at its end.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SearchWords {
    pub words: String,
    pub year: Option<i32>,
}

/// "Dune 2021" or "Dune (2021)": the server would look for the year in the titles. A year alone is a title ("1917").
#[uniffi::export]
pub fn search_words(text: &str) -> SearchWords {
    let text = text.trim();
    let alone = || SearchWords {
        words: text.into(),
        year: None,
    };
    let Some((words, last)) = text.rsplit_once(char::is_whitespace) else {
        return alone();
    };
    let digits = last
        .strip_prefix('(')
        .and_then(|l| l.strip_suffix(')'))
        .unwrap_or(last);
    let is_year = digits.len() == 4 && digits.bytes().all(|b| b.is_ascii_digit());
    match digits.parse() {
        Ok(year) if is_year && (1870..=2100).contains(&year) => SearchWords {
            words: words.trim_end().into(),
            year: Some(year),
        },
        _ => alone(),
    }
}

impl JellyfinClient {
    /// The best titles first. With a year at the end of the text: the titles that hold it as it is ("Blade Runner 2049"),
    /// then those of that year ("Dune 2021").
    async fn find(
        &self,
        text: &str,
        parent: Option<&str>,
        types: &str,
        limit: u32,
    ) -> Result<Vec<Movie>, JellyfinError> {
        let text = text.trim();
        if text.is_empty() {
            return Ok(Vec::new());
        }
        let limit = limit.clamp(1, 200);
        let SearchWords { words, year } = search_words(text);
        let Some(year) = year else {
            return self.find_named(text, None, parent, types, limit).await;
        };
        let (named, dated) = tokio::join!(
            self.find_named(text, None, parent, types, limit),
            self.find_named(&words, Some(year), parent, types, limit)
        );
        let mut found = named?;
        for item in dated? {
            if !found.iter().any(|known| known.id == item.id) {
                found.push(item);
            }
        }
        found.truncate(limit as usize);
        Ok(found)
    }

    async fn find_named(
        &self,
        name: &str,
        year: Option<i32>,
        parent: Option<&str>,
        types: &str,
        limit: u32,
    ) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let (limit, year) = (limit.to_string(), year.map(|y| y.to_string()));
        let mut query = vec![
            ("userId", user_id.as_str()),
            ("searchTerm", name),
            ("recursive", "true"),
            ("limit", limit.as_str()),
            ("enableTotalRecordCount", "false"),
            ("includeItemTypes", types),
            (
                "fields",
                "Overview,Genres,DateCreated,SortName,PremiereDate,PrimaryImageAspectRatio,ImageBlurHashes,ParentId,SeriesName,SeriesId,SeasonId,SeasonName,IndexNumber,ParentIndexNumber,Type,UserData",
            ),
        ];
        query.extend(year.as_deref().map(|year| ("years", year)));
        query.extend(parent.map(|id| ("parentId", id)));
        let response: ItemsResponse<Movie> = self.get_json("/Items", &query).await?;
        Ok(response.items)
    }
}

impl From<&ServerTrack> for StreamInfo {
    fn from(s: &ServerTrack) -> Self {
        Self {
            codec: s.codec.clone().unwrap_or_default(),
            language: s.language.clone().filter(|l| !l.is_empty()),
            channels: s.channels,
            is_default: s.is_default,
            is_external: s.is_external,
            title: s.display_title.clone(),
            profile: s.profile.clone().filter(|p| !p.is_empty()),
            channel_layout: s.channel_layout.clone().filter(|l| !l.is_empty()),
            index: s.index,
        }
    }
}

impl From<ServerSource> for MediaVersion {
    fn from(source: ServerSource) -> Self {
        let video = source.media_streams.iter().find(|s| s.kind == "Video");
        let tracks = |kind: &str| {
            source
                .media_streams
                .iter()
                .filter(|s| s.kind == kind)
                .map(StreamInfo::from)
                .collect()
        };
        Self {
            info: MediaInfo {
                container: source.container.clone(),
                video_codec: video.and_then(|v| v.codec.clone()),
                width: video.and_then(|v| v.width),
                height: video.and_then(|v| v.height),
                video_range: video.and_then(|v| v.video_range_type.clone()),
                dolby_vision_profile: video.and_then(|v| v.dv_profile),
                video_bit_depth: video.and_then(|v| v.bit_depth),
                audio: tracks("Audio"),
                subtitles: tracks("Subtitle"),
            },
            id: source.id,
            name: source.name.filter(|n| !n.trim().is_empty()),
            size_bytes: source.size.filter(|n| *n > 0),
            bitrate: source.bitrate.filter(|n| *n > 0),
            run_time_ticks: source.run_time_ticks,
        }
    }
}
