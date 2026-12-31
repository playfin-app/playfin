//! Conversion by the server: negotiation (`PlaybackInfo`) and end of a conversion.
//!
//! The app plays the files as they are whenever it can. This is for the rest: a file the player cannot read, or a
//! connection too slow for it. The address checks come from the TV client (branch `feat/webos`).

use super::*;

/// Bitrate asked for when only the format is a problem: high enough to keep the quality of the source (the server
/// never goes above it).
const UNLIMITED_BITRATE: u64 = 120_000_000;

/// What the app wants to play, and within which limits.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ConversionRequest {
    pub item_id: String,
    /// File to play (`MediaVersion::id`). None: the default one, with the sound track chosen by the server.
    pub source_id: Option<String>,
    /// Sound track (`StreamInfo::index`): a converted stream only has one.
    pub audio_index: Option<i32>,
    pub max_bitrate: Option<u64>,
    pub max_width: Option<u32>,
    /// The server may answer that the file fits the limits as it is. False once the player failed to read it.
    pub allow_direct_play: bool,
    /// The server may keep the picture and only change the container or the sound (light). False if that failed too.
    pub allow_copy: bool,
}

/// Answer of the server to a `ConversionRequest`.
#[derive(Clone, uniffi::Record)]
pub struct ServerStream {
    pub method: PlayMethod,
    /// Address of the stream (empty for `DirectPlay`: see `stream_url`). It holds the access token: never logged.
    pub url: String,
    /// To give back in the reports: they keep the conversion alive, and the last one ends it.
    pub session_id: String,
    pub source_id: String,
    /// Sound track in the stream.
    pub audio_index: Option<i32>,
    /// Subtitles of the file, which a converted stream does not carry: given separately, in step with it.
    pub subtitles: Vec<ExternalSubtitle>,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct PlaybackInfoResponse {
    #[serde(default)]
    media_sources: Vec<NegotiatedSource>,
    play_session_id: Option<String>,
    error_code: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct NegotiatedSource {
    id: String,
    #[serde(default)]
    supports_direct_play: bool,
    #[serde(default)]
    supports_transcoding: bool,
    transcoding_url: Option<String>,
    default_audio_stream_index: Option<i32>,
    #[serde(default)]
    media_streams: Vec<NegotiatedStream>,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct NegotiatedStream {
    #[serde(rename = "Type")]
    kind: String,
    language: Option<String>,
    display_title: Option<String>,
    delivery_method: Option<String>,
    delivery_url: Option<String>,
}

/// What this player accepts. Everything in direct play: whether it can read a file, it tells by itself.
fn device_profile(max_bitrate: u64, max_width: Option<u32>) -> serde_json::Value {
    let conditions: Vec<_> = max_width
        .map(|width| {
            serde_json::json!({
                "Type": "Video",
                "Conditions": [{
                    "Condition": "LessThanEqual", "Property": "Width",
                    "Value": width.to_string(), "IsRequired": false
                }]
            })
        })
        .into_iter()
        .collect();
    // In this order: a format that is not in the list is converted to the first one. SRT follows the subtitle
    // settings of the app, ASS has its own look. No burnt-in subtitles: they force a conversion of the picture.
    let subtitles: Vec<_> = ["srt", "ass", "ssa", "vtt", "pgssub"]
        .iter()
        .map(|format| serde_json::json!({ "Format": format, "Method": "External" }))
        .collect();
    serde_json::json!({
        "Name": "Playfin Mac",
        "MaxStreamingBitrate": max_bitrate,
        "MaxStaticBitrate": max_bitrate,
        "DirectPlayProfiles": [{ "Type": "Video" }],
        "TranscodingProfiles": [{
            "Type": "Video",
            "Context": "Streaming",
            "Protocol": "hls",
            "Container": "ts",
            "VideoCodec": "hevc,h264",
            "AudioCodec": "aac,ac3,eac3,mp3",
            "MaxAudioChannels": "6",
            "MinSegments": 1,
            "BreakOnNonKeyFrames": false
        }],
        "CodecProfiles": conditions,
        "SubtitleProfiles": subtitles
    })
}

/// Reasons why the server converts, read in the address it gives.
fn transcode_reasons(url: &str) -> Vec<String> {
    let Ok(parsed) = reqwest::Url::parse(url) else {
        return Vec::new();
    };
    parsed
        .query_pairs()
        .filter(|(name, _)| name.eq_ignore_ascii_case("TranscodeReasons"))
        .flat_map(|(_, value)| {
            value
                .split(',')
                .map(|r| r.trim().to_string())
                .collect::<Vec<_>>()
        })
        .filter(|r| !r.is_empty())
        .collect()
}

/// Is the picture itself converted, or only the container and the sound? `DirectPlayError` (the player failed) says
/// nothing about it: the server then keeps the picture when it can.
fn converts_picture(reasons: &[String], allow_copy: bool) -> bool {
    !allow_copy
        || reasons.iter().any(|r| {
            r.starts_with("Video")
                || r == "ContainerBitrateExceedsLimit"
                || r == "RefFramesNotSupported"
                || r == "AnamorphicVideoNotSupported"
                || r == "InterlacedVideoNotSupported"
        })
}

/// Full address of a path given by the server. Refused if it leads to another server: the player sends the access
/// token with every request.
fn resolve_same_origin_url(server_url: &str, raw: &str) -> Result<String, JellyfinError> {
    let invalid = |what: &str| JellyfinError::InvalidInput(format!("{what} playback address"));
    let base = reqwest::Url::parse(server_url.trim()).map_err(|_| invalid("Invalid server"))?;
    let raw = raw.trim();
    if raw.is_empty() || raw.starts_with("//") {
        return Err(invalid("Invalid"));
    }
    let resolved = if raw.starts_with("http://") || raw.starts_with("https://") {
        reqwest::Url::parse(raw)
    } else {
        // Behind a reverse proxy with a path ("/jellyfin"), the server sometimes gives it and sometimes not.
        let prefix = base.path().trim_end_matches('/');
        let path = raw.strip_prefix(prefix).filter(|p| p.starts_with('/'));
        let path = path.unwrap_or(raw).trim_start_matches('/');
        reqwest::Url::parse(&format!(
            "{}/{path}",
            server_url.trim().trim_end_matches('/')
        ))
    }
    .map_err(|_| invalid("Malformed"))?;
    if resolved.origin() != base.origin() {
        return Err(invalid("Cross-origin"));
    }
    Ok(resolved.to_string())
}

#[uniffi::export(async_runtime = "tokio")]
impl JellyfinClient {
    /// Asks the server how to play an item within these limits. Nothing is converted yet: the server starts when the
    /// player opens the address.
    pub async fn negotiate_playback(
        &self,
        request: ConversionRequest,
    ) -> Result<ServerStream, JellyfinError> {
        let user_id = self.user_id()?;
        let max_bitrate = request.max_bitrate.unwrap_or(UNLIMITED_BITRATE);
        let mut body = serde_json::json!({
            "UserId": user_id,
            "MaxStreamingBitrate": max_bitrate,
            // -1: no subtitle chosen by the server, it would burn it into the picture.
            "SubtitleStreamIndex": -1,
            "AutoOpenLiveStream": true,
            "EnableDirectPlay": request.allow_direct_play,
            "EnableDirectStream": true,
            "EnableTranscoding": true,
            "AllowVideoStreamCopy": request.allow_copy,
            "AllowAudioStreamCopy": request.allow_copy,
            "DeviceProfile": device_profile(max_bitrate, request.max_width),
        });
        // The server only reads the sound track along with the file it belongs to.
        let asked_audio = request.source_id.as_ref().and(request.audio_index);
        if let Some(source) = &request.source_id {
            body["MediaSourceId"] = source.as_str().into();
        }
        if let Some(index) = asked_audio {
            body["AudioStreamIndex"] = index.into();
        }
        let info: PlaybackInfoResponse = self
            .send(
                self.http()?
                    .post(self.url(&format!("/Items/{}/PlaybackInfo", request.item_id)))
                    .json(&body),
            )
            .await?
            .json()
            .await?;

        if let Some(code) = info.error_code.filter(|c| !c.trim().is_empty()) {
            return Err(match code.as_str() {
                "NotAllowed" => JellyfinError::Forbidden("playback".into()),
                "NoCompatibleStream" => JellyfinError::NotFound("file to play".into()),
                other => JellyfinError::InvalidInput(format!("playback refused ({other})")),
            });
        }
        let source = match &request.source_id {
            Some(id) => info.media_sources.iter().find(|s| s.id == *id),
            None => info.media_sources.first(),
        }
        .ok_or_else(|| JellyfinError::NotFound("file to play".into()))?;
        let session_id = info
            .play_session_id
            .filter(|s| !s.trim().is_empty())
            .ok_or_else(|| JellyfinError::Decode("no playback session".into()))?;

        if request.allow_direct_play && source.supports_direct_play {
            return Ok(ServerStream {
                method: PlayMethod::DirectPlay,
                url: String::new(),
                session_id,
                source_id: source.id.clone(),
                audio_index: None,
                subtitles: Vec::new(),
            });
        }
        let server = self.server_url();
        let raw_url = source
            .transcoding_url
            .as_deref()
            .filter(|u| source.supports_transcoding && !u.trim().is_empty())
            // Account without the right to convert.
            .ok_or_else(|| JellyfinError::Forbidden("conversion".into()))?;
        let url = resolve_same_origin_url(&server, raw_url)?;
        let method = if converts_picture(&transcode_reasons(&url), request.allow_copy) {
            PlayMethod::Transcode
        } else {
            PlayMethod::DirectStream
        };
        let subtitles = source
            .media_streams
            .iter()
            .filter(|s| s.kind == "Subtitle" && s.delivery_method.as_deref() == Some("External"))
            .filter_map(|s| {
                Some(ExternalSubtitle {
                    // Elsewhere than on this server: left out, the player would send it the access token.
                    url: resolve_same_origin_url(&server, s.delivery_url.as_deref()?).ok()?,
                    title: s.display_title.clone().unwrap_or_default(),
                    language: s.language.clone().filter(|l| !l.is_empty()),
                    path: None,
                })
            })
            .collect();
        Ok(ServerStream {
            method,
            url,
            session_id,
            source_id: source.id.clone(),
            audio_index: asked_audio.or(source.default_audio_stream_index),
            subtitles,
        })
    }

    /// Tells the server that a conversion is no longer needed: it stops working on it and deletes its files.
    /// No visible effect on a failure: the server also stops by itself after a while.
    pub async fn stop_conversion(&self, session_id: String) {
        let Ok(http) = self.http() else { return };
        let request = http.delete(self.url("/Videos/ActiveEncodings")).query(&[
            ("deviceId", self.device_id.as_str()),
            ("playSessionId", session_id.as_str()),
        ]);
        let _ = self.send(request).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SERVER: &str = "http://nas.example.com:8096";

    #[test]
    fn addresses_stay_on_the_server() {
        let ok = |server: &str, raw: &str| resolve_same_origin_url(server, raw).unwrap();
        assert_eq!(
            ok(SERVER, "/videos/1/master.m3u8?a=b"),
            "http://nas.example.com:8096/videos/1/master.m3u8?a=b"
        );
        let proxied = "https://example.com/jellyfin";
        for raw in ["/videos/1/master.m3u8", "/jellyfin/videos/1/master.m3u8"] {
            assert_eq!(
                ok(proxied, raw),
                "https://example.com/jellyfin/videos/1/master.m3u8"
            );
        }
        // "/jelly" is not the prefix of "/jellyfish".
        assert_eq!(
            ok("https://example.com/jelly", "/jellyfish/x"),
            "https://example.com/jelly/jellyfish/x"
        );
        for raw in [
            "https://evil.example.com/videos/1",
            "//evil.example.com/videos/1",
            "http://nas.example.com:9999/videos/1",
            "",
        ] {
            assert!(resolve_same_origin_url(SERVER, raw).is_err(), "{raw}");
        }
    }

    #[test]
    fn only_a_change_of_the_picture_is_a_conversion_of_it() {
        let method = |reasons: &str| {
            let url = format!("{SERVER}/videos/1/master.m3u8?x=1&TranscodeReasons={reasons}");
            converts_picture(&transcode_reasons(&url), true)
        };
        assert!(!method("ContainerNotSupported,AudioCodecNotSupported"));
        assert!(!method("DirectPlayError"));
        assert!(method("AudioCodecNotSupported%2CVideoCodecNotSupported"));
        assert!(method("ContainerBitrateExceedsLimit"));
        assert!(converts_picture(&[], false), "the copy was forbidden");
    }

    #[test]
    fn the_profile_only_limits_what_was_asked() {
        let free = device_profile(UNLIMITED_BITRATE, None);
        assert!(free["CodecProfiles"].as_array().unwrap().is_empty());
        assert!(
            free["DirectPlayProfiles"][0].get("VideoCodec").is_none(),
            "every format"
        );
        let limited = device_profile(4_000_000, Some(1280));
        assert_eq!(limited["MaxStreamingBitrate"], 4_000_000);
        assert_eq!(
            limited["CodecProfiles"][0]["Conditions"][0]["Value"],
            "1280"
        );
        assert_eq!(limited["SubtitleProfiles"][0]["Format"], "srt");
    }
}
