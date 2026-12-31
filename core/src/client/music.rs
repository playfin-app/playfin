//! Lyrics and mixes made by the server.

use super::*;

const SONG_FIELDS: &str = "Genres,DateCreated,SortName,PremiereDate,PrimaryImageAspectRatio,ImageBlurHashes,ParentId,IndexNumber,ParentIndexNumber,Type,UserData";

/// A line of a song.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LyricLine {
    pub text: String,
    /// When it is sung. None: these lyrics do not follow the song.
    pub start_seconds: Option<f64>,
}

#[uniffi::export(async_runtime = "tokio")]
impl JellyfinClient {
    /// Lyrics of a song, line by line. Empty if the server has none.
    pub async fn lyrics(&self, item_id: String) -> Result<Vec<LyricLine>, JellyfinError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Lyrics {
            #[serde(default)]
            lyrics: Vec<Line>,
            #[serde(default)]
            metadata: Metadata,
        }
        #[derive(Deserialize, Default)]
        #[serde(rename_all = "PascalCase", default)]
        struct Metadata {
            /// Ticks to add to every line.
            offset: Option<i64>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Line {
            #[serde(default)]
            text: String,
            start: Option<i64>,
        }
        let found: Lyrics = match self
            .get_json(&format!("/Audio/{item_id}/Lyrics"), &[])
            .await
        {
            Err(JellyfinError::NotFound(_)) => return Ok(Vec::new()),
            other => other?,
        };
        let offset = found.metadata.offset.unwrap_or(0);
        let seconds = |ticks: i64| (ticks.saturating_add(offset).max(0) as f64) / 10_000_000.0;
        let lines = found.lyrics.into_iter().map(|line| LyricLine {
            text: line.text.trim().to_string(),
            start_seconds: line.start.map(seconds),
        });
        Ok(lines.collect())
    }

    /// Songs that go well with this one (a song, an album, an artist or a playlist), chosen by the server.
    pub async fn instant_mix(
        &self,
        item_id: String,
        limit: u32,
    ) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let limit = limit.clamp(1, 300).to_string();
        let query = [
            ("userId", user_id.as_str()),
            ("limit", limit.as_str()),
            ("fields", SONG_FIELDS),
        ];
        let response: ItemsResponse<Movie> = self
            .get_json(&format!("/Items/{item_id}/InstantMix"), &query)
            .await?;
        Ok(response.items)
    }

    /// Songs of a whole music library at random, all artists together. `genre`: only these.
    pub async fn random_songs(
        &self,
        library_id: String,
        genre: Option<String>,
        limit: u32,
    ) -> Result<Vec<Movie>, JellyfinError> {
        let user_id = self.user_id()?;
        let limit = limit.clamp(1, 300).to_string();
        let mut query = vec![
            ("userId", user_id.as_str()),
            ("parentId", library_id.as_str()),
            ("includeItemTypes", "Audio"),
            ("recursive", "true"),
            ("sortBy", "Random"),
            ("limit", limit.as_str()),
            ("fields", SONG_FIELDS),
        ];
        if let Some(genre) = genre.as_deref().filter(|g| !g.is_empty()) {
            query.push(("genres", genre));
        }
        let response: ItemsResponse<Movie> = self.get_json("/Items", &query).await?;
        Ok(response.items)
    }
}

/// Line being sung at a position (None before the first one, or if the lyrics do not follow the song).
#[uniffi::export]
pub fn current_lyric(lines: &[LyricLine], seconds: f64) -> Option<u32> {
    lines
        .iter()
        .enumerate()
        .filter(|(_, line)| line.start_seconds.is_some_and(|start| start <= seconds))
        .max_by(|(i, a), (j, b)| {
            let (a, b) = (
                a.start_seconds.unwrap_or(0.0),
                b.start_seconds.unwrap_or(0.0),
            );
            a.total_cmp(&b).then(i.cmp(j))
        })
        .and_then(|(index, _)| u32::try_from(index).ok())
}

/// Volume change (dB) that brings a song to the level of the others. The server measured it; the album keeps the
/// differences wanted between its songs. Never up: the peaks of a quiet song are not known, they would crackle. The few
/// songs quieter than the level of the server (-18 LUFS) stay as they are.
#[uniffi::export]
pub fn normalization_gain(track: Option<f32>, album: Option<f32>, plays_album: bool) -> f32 {
    let gain = if plays_album { album.or(track) } else { track };
    match gain {
        Some(value) if value.is_finite() => value.clamp(-24.0, 0.0),
        _ => 0.0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(start: Option<f64>) -> LyricLine {
        LyricLine {
            text: "la".into(),
            start_seconds: start,
        }
    }

    #[test]
    fn the_line_follows_the_song() {
        let lines = [
            line(Some(1.0)),
            line(Some(5.0)),
            line(Some(5.0)),
            line(Some(9.0)),
        ];
        assert_eq!(current_lyric(&lines, 0.5), None);
        assert_eq!(current_lyric(&lines, 1.0), Some(0));
        assert_eq!(
            current_lyric(&lines, 6.0),
            Some(2),
            "two lines at once: the last"
        );
        assert_eq!(current_lyric(&lines, 500.0), Some(3));
        assert_eq!(current_lyric(&[line(None), line(None)], 5.0), None);
        assert_eq!(current_lyric(&[], 5.0), None);
    }

    #[test]
    fn songs_reach_the_same_level() {
        assert_eq!(normalization_gain(Some(-7.5), Some(-6.0), false), -7.5);
        assert_eq!(normalization_gain(Some(-7.5), Some(-6.0), true), -6.0);
        assert_eq!(normalization_gain(Some(-7.5), None, true), -7.5);
        assert_eq!(normalization_gain(None, Some(-6.0), false), 0.0);
        assert_eq!(normalization_gain(Some(5.0), None, false), 0.0);
        assert_eq!(normalization_gain(Some(f32::NAN), None, false), 0.0);
    }
}
