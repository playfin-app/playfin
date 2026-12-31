//! Application settings (the core's `settings` module): saved in a JSON file,
//! validated here, and translated into options for the player. The front end only displays them.

use crate::JellyfinError;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::Mutex;

const FILE_NAME: &str = "settings.json";

/// An option of the mpv player (name, value).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MpvOption {
    pub name: String,
    pub value: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
#[serde(default)]
pub struct AppSettings {
    /// Preferred audio language (ISO code, e.g. "fr"). Empty: system language.
    pub audio_language: String,
    /// Preferred subtitle language. Empty: system language.
    pub subtitle_language: String,
    pub skip_back_seconds: u32,
    pub skip_forward_seconds: u32,
    pub auto_play_next: bool,
    /// Player volume (0 to 100), kept from one playback to the next.
    pub player_volume: u32,
    pub hardware_decoding: bool,
    /// "xsmall", "small", "medium" or "large".
    pub subtitle_size: String,
    /// "white", "yellow" or "green".
    pub subtitle_color: String,
    /// "none", "translucent" or "black".
    pub subtitle_background: String,
    /// HDR video: "auto" (real HDR on a display that can show it, converted to SDR elsewhere) or "off"
    /// (always converted to SDR).
    pub hdr_mode: String,
    /// Audio channels sent to the output: "auto" (all of them, 5.1 / 7.1 on a surround system) or "stereo".
    pub audio_channels: String,
    /// Dolby Digital, Dolby Digital Plus and DTS sent as they are to an amplifier (HDMI / optical), which decodes them.
    pub audio_passthrough: bool,
    /// Loud scenes quieter, bass lowered: to watch at night.
    pub night_mode: bool,
    /// Songs brought to the same volume, measured by the server.
    pub same_volume: bool,
    /// Queue of songs: "off", "all" (starts again at its end) or "one" (the same song).
    pub music_repeat: String,
    /// Asks whether someone is still watching after this many videos started by themselves (0: never).
    pub ask_still_watching_after: u32,
    /// Smoother motion (24 fps films on a 60 Hz display): frames timed on the display, blended when needed.
    pub smooth_motion: bool,
    /// "low", "normal", "high" or "custom".
    pub cache_preset: String,
    /// "custom" preset: memory ahead (MiB), memory behind (MiB) and seconds kept ahead.
    pub custom_cache_max_mib: u32,
    pub custom_cache_back_mib: u32,
    pub custom_cache_secs: u32,
    /// Free mpv options (one `name=value` per line), used with the "custom" preset.
    pub custom_mpv_options: String,
    /// Keep the playback cache on disk rather than in memory.
    pub cache_on_disk: bool,
    pub image_cache_limit_mb: u32,
    /// Downloads: connections per file (1 to 16).
    pub download_connections: u32,
    /// Simultaneous downloads (1 to 5).
    pub download_concurrent: u32,
    /// Speed limit in KiB/s (0 = none).
    pub download_bandwidth_kbps: u32,
    /// Downloads folder (empty = ~/Movies/Playfin).
    pub download_folder: String,
    /// Attempts per segment before failing.
    pub download_retries: u32,
    /// External subtitles to download: "all", "preferred" or "none".
    pub download_subtitles: String,
    /// Episodes downloaded ahead of the one being watched (0: none).
    pub download_next_episodes: u32,
    /// Delete a download once watched to the end.
    pub delete_after_watched: bool,
    /// Titles of the library found by Spotlight.
    pub spotlight: bool,
    /// Small player in the menu bar while music or an audiobook plays.
    pub menu_bar_player: bool,
    /// "error", "warning", "info" or "debug".
    pub log_level: String,
}

impl Default for AppSettings {
    fn default() -> Self {
        Self {
            audio_language: String::new(),
            subtitle_language: String::new(),
            skip_back_seconds: 10,
            skip_forward_seconds: 10,
            auto_play_next: true,
            player_volume: 100,
            hardware_decoding: true,
            subtitle_size: "medium".into(),
            subtitle_color: "white".into(),
            subtitle_background: "none".into(),
            hdr_mode: "auto".into(),
            audio_channels: "auto".into(),
            audio_passthrough: false,
            night_mode: false,
            same_volume: false,
            music_repeat: "off".into(),
            ask_still_watching_after: 4,
            smooth_motion: false,
            cache_preset: "normal".into(),
            custom_cache_max_mib: 150,
            custom_cache_back_mib: 50,
            custom_cache_secs: 120,
            custom_mpv_options: String::new(),
            cache_on_disk: false,
            image_cache_limit_mb: 1024,
            download_connections: 4,
            download_concurrent: 2,
            download_bandwidth_kbps: 0,
            download_folder: String::new(),
            download_retries: 5,
            download_subtitles: "preferred".into(),
            download_next_episodes: 0,
            delete_after_watched: false,
            spotlight: true,
            menu_bar_player: true,
            log_level: "info".into(),
        }
    }
}

#[uniffi::export]
pub fn default_settings() -> AppSettings {
    AppSettings::default()
}

fn one_of(value: &str, allowed: &[&str], fallback: &str) -> String {
    if allowed.contains(&value) {
        value.to_string()
    } else {
        fallback.to_string()
    }
}

fn language_code(value: &str) -> String {
    let code: String = value
        .trim()
        .chars()
        .filter(|c| c.is_ascii_alphabetic())
        .take(3)
        .collect::<String>()
        .to_ascii_lowercase();
    if code.len() >= 2 { code } else { String::new() }
}

impl AppSettings {
    /// Brings every value back into an acceptable range (a hand-edited file must not break anything).
    pub fn sanitized(mut self) -> Self {
        self.skip_back_seconds = self.skip_back_seconds.clamp(1, 120);
        self.skip_forward_seconds = self.skip_forward_seconds.clamp(1, 120);
        self.image_cache_limit_mb = self.image_cache_limit_mb.clamp(100, 100_000);
        self.player_volume = self.player_volume.min(100);
        self.custom_cache_max_mib = self.custom_cache_max_mib.clamp(16, 4096);
        self.custom_cache_back_mib = self.custom_cache_back_mib.clamp(8, 2048);
        self.custom_cache_secs = self.custom_cache_secs.clamp(10, 3600);
        self.download_connections = self.download_connections.clamp(1, 16);
        self.download_concurrent = self.download_concurrent.clamp(1, 5);
        self.download_retries = self.download_retries.min(20);
        self.download_subtitles = one_of(
            &self.download_subtitles,
            &["all", "preferred", "none"],
            "preferred",
        );
        self.download_folder = self.download_folder.trim().to_string();
        self.audio_language = language_code(&self.audio_language);
        self.subtitle_language = language_code(&self.subtitle_language);
        self.hdr_mode = one_of(&self.hdr_mode, &["auto", "off"], "auto");
        self.audio_channels = one_of(&self.audio_channels, &["auto", "stereo"], "auto");
        self.ask_still_watching_after = self.ask_still_watching_after.min(20);
        self.music_repeat = one_of(&self.music_repeat, &["off", "all", "one"], "off");
        self.download_next_episodes = self.download_next_episodes.min(10);
        self.subtitle_size = one_of(
            &self.subtitle_size,
            &["xsmall", "small", "medium", "large"],
            "medium",
        );
        self.subtitle_color = one_of(&self.subtitle_color, &["white", "yellow", "green"], "white");
        self.subtitle_background = one_of(
            &self.subtitle_background,
            &["none", "translucent", "black"],
            "none",
        );
        self.cache_preset = one_of(
            &self.cache_preset,
            &["low", "normal", "high", "custom"],
            "normal",
        );
        self.log_level = one_of(
            &self.log_level,
            &["error", "warning", "info", "debug"],
            "info",
        );
        self
    }
}

/// (demuxer-max-bytes, demuxer-max-back-bytes, cache-secs, max memory in MiB) of a preset.
fn preset_values(preset: &str) -> (&'static str, &'static str, u32, u32) {
    match preset {
        "low" => ("50MiB", "20MiB", 30, 70),
        "high" => ("500MiB", "150MiB", 600, 650),
        _ => ("150MiB", "50MiB", 120, 200),
    }
}

/// Approximate maximum memory (MiB) of a preset, to show it in the settings.
#[uniffi::export]
pub fn cache_preset_memory_mib(preset: String) -> u32 {
    preset_values(&preset).3
}

/// Approximate maximum memory (MiB) of the settings, custom preset included.
#[uniffi::export]
pub fn settings_cache_memory_mib(settings: AppSettings) -> u32 {
    let s = settings.sanitized();
    if s.cache_preset == "custom" {
        s.custom_cache_max_mib + s.custom_cache_back_mib
    } else {
        preset_values(&s.cache_preset).3
    }
}

/// mpv options allowed in the "custom" preset. Closed list: a free option such as `script`
/// or `input-ipc-server` could run code or open access to the player.
const ALLOWED_CUSTOM_PREFIXES: &[&str] = &[
    "demuxer-",
    "cache",
    "hr-seek",
    "network-timeout",
    "vd-lavc-",
    "ad-lavc-",
    "audio-buffer",
    "audio-delay",
    "sub-delay",
    "video-sync",
    "framedrop",
    "deband",
    "scale",
    "cscale",
    "dscale",
    "tone-mapping",
    "hdr-",
    "target-",
    "gamma",
];

/// Reads the free `name=value` text (one option per line, `#` for a comment) and refuses everything that
/// is not in the allowed list.
#[uniffi::export]
pub fn validate_custom_mpv_options(text: String) -> Result<Vec<MpvOption>, JellyfinError> {
    let mut options = Vec::new();
    for (index, raw) in text.lines().enumerate() {
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let Some((name, value)) = line.split_once('=') else {
            return Err(JellyfinError::InvalidInput(format!(
                "line {}: write \"name=value\"",
                index + 1
            )));
        };
        let name = name.trim().trim_start_matches("--");
        let value = value.trim();
        let name_ok = !name.is_empty()
            && name
                .chars()
                .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-');
        let value_ok = !value.is_empty() && !value.chars().any(|c| c.is_control());
        if !name_ok || !value_ok {
            return Err(JellyfinError::InvalidInput(format!(
                "line {}: invalid name or value",
                index + 1
            )));
        }
        if !ALLOWED_CUSTOM_PREFIXES.iter().any(|p| name.starts_with(p)) {
            return Err(JellyfinError::InvalidInput(format!(
                "line {}: the option \"{name}\" is not allowed",
                index + 1
            )));
        }
        options.push(MpvOption {
            name: name.to_string(),
            value: value.to_string(),
        });
    }
    Ok(options)
}

fn comma_list(first: &str, system: &[String]) -> Option<String> {
    let mut codes: Vec<String> = Vec::new();
    if !first.is_empty() {
        codes.push(first.to_string());
    }
    for code in system {
        if !codes.contains(code) {
            codes.push(code.clone());
        }
    }
    (!codes.is_empty()).then(|| codes.join(","))
}

fn mpv_log_level(level: &str) -> &'static str {
    match level {
        "error" => "error",
        "warning" => "warn",
        "debug" => "v",
        _ => "info",
    }
}

/// Night mode of the Dolby formats: the studio wrote in the sound how to reduce it (the decoder ignores it otherwise).
fn add_night_mode(s: &AppSettings, add: &mut impl FnMut(&str, String)) {
    add(
        "ad-lavc-ac3drc",
        if s.night_mode { "1" } else { "0" }.into(),
    );
    add(
        "ad-lavc-o",
        if s.night_mode { "heavy_compr=1" } else { "" }.into(),
    );
}

/// mpv options to set again when the sound changes during a playback. `voices`: see `audio_filter`.
#[uniffi::export]
pub fn sound_options(mut settings: AppSettings, voices: String) -> Vec<MpvOption> {
    const NAMES: [&str; 3] = ["ad-lavc-ac3drc", "ad-lavc-o", "audio-spdif"];
    // The sound is changed on the way: it can no longer be sent as it is to an amplifier.
    settings.audio_passthrough &= Voices::named(&voices).is_none();
    let options = mpv_options(settings, Vec::new());
    NAMES
        .iter()
        .map(|name| {
            let value = options.iter().find(|o| o.name == *name);
            MpvOption {
                name: name.to_string(),
                value: value.map(|o| o.value.clone()).unwrap_or_default(),
            }
        })
        .collect()
}

/// Layouts whose third channel is the centre one, where films put the voices, with their number of channels. The fourth
/// one is the bass when the name ends in ".1".
const LAYOUTS_WITH_A_CENTRE: &[(&str, usize)] = &[
    ("3.0", 3),
    ("3.1", 4),
    ("4.0", 4),
    ("4.1", 5),
    ("5.0", 5),
    ("5.0(side)", 5),
    ("5.1", 6),
    ("5.1(side)", 6),
    ("6.0", 6),
    ("6.1", 7),
    ("7.0", 7),
    ("7.1", 8),
    ("7.1(wide)", 8),
    ("7.1(wide-side)", 8),
];

/// Is there a channel where the voices are? Only then can they be brought out.
#[uniffi::export]
pub fn has_voice_channel(channels: &str) -> bool {
    LAYOUTS_WITH_A_CENTRE.iter().any(|(l, _)| *l == channels)
}

/// How the voices are brought out. Measured on speech over music, heard in stereo: 6 dB more between them for "light",
/// 10 dB for "strong", without going over the loudest scenes of the film as it was mixed.
struct Voices {
    /// Volume of the other channels, and of the bass.
    rest: f64,
    bass: f64,
    /// Voices also played by the front speakers. Louder in the centre alone, a shout would be distorted.
    sides: f64,
    /// Boost of the frequencies that make words clear (dB).
    clarity: f64,
}

impl Voices {
    fn named(name: &str) -> Option<Self> {
        let (rest, bass, sides, clarity) = match name {
            "light" => (0.6, 0.5, 0.25, 2.0),
            "strong" => (0.35, 0.25, 0.45, 3.0),
            _ => return None,
        };
        Some(Self {
            rest,
            bass,
            sides,
            clarity,
        })
    }
}

/// Filter for clearer voices and for the night, as mpv's `af` option (empty: none). `voices`: "off", "light" or "strong",
/// for the current video only. `channels`: layout of the sound as mpv names it ("stereo", "5.1(side)").
///
/// The FFmpeg of the app has no compressor: only volumes per channel and an equaliser. Without a centre channel, the
/// voices are mixed with the rest: nothing there can bring them out (1 dB at best), and nothing is changed.
#[uniffi::export]
pub fn audio_filter(settings: AppSettings, voices: String, channels: String) -> String {
    let mut filters: Vec<String> = Vec::new();
    let night = settings.night_mode;
    if let Some((layout, count)) = LAYOUTS_WITH_A_CENTRE.iter().find(|(l, _)| *l == channels) {
        let voices = Voices::named(&voices);
        if voices.is_some() || night {
            let has_bass = layout.contains(".1");
            let v = voices.unwrap_or(Voices {
                rest: 1.0,
                bass: 1.0,
                sides: 0.0,
                clarity: 0.0,
            });
            // At night, everything but the voices is lowered, the bass most of all: it goes through the walls.
            let (rest, bass) = if night {
                (v.rest * 0.75, v.bass * 0.3)
            } else {
                (v.rest, v.bass)
            };
            let parts: Vec<String> = (0..*count)
                .map(|c| match c {
                    0 | 1 if v.sides > 0.0 => {
                        format!("c{c}={rest:.2}*c{c}+{:.2}*c2", v.sides)
                    }
                    2 => "c2=1.00*c2".into(),
                    3 if has_bass => format!("c3={bass:.2}*c3"),
                    _ => format!("c{c}={rest:.2}*c{c}"),
                })
                .collect();
            filters.push(format!("pan={layout}|{}", parts.join("|")));
            if v.clarity > 0.0 {
                filters.push(format!("equalizer=f=2600:t=o:w=2:g={:.1}", v.clarity));
            }
        }
    } else if night && !channels.is_empty() {
        filters.push("equalizer=f=60:t=o:w=2:g=-9".into());
    }
    if filters.is_empty() {
        return String::new();
    }
    format!("lavfi=[{}]", filters.join(","))
}

/// All the mpv options to apply at the start of a playback, computed from the settings.
/// `system_languages`: the system's preferred languages (ISO codes), used after the chosen language.
#[uniffi::export]
pub fn mpv_options(settings: AppSettings, system_languages: Vec<String>) -> Vec<MpvOption> {
    let s = settings.sanitized();
    let mut options: Vec<(String, String)> = Vec::new();
    let mut add = |name: &str, value: String| options.push((name.to_string(), value));

    add(
        "hwdec",
        if s.hardware_decoding {
            "videotoolbox"
        } else {
            "no"
        }
        .into(),
    );
    add("cache", "yes".into());
    add("demuxer-seekable-cache", "yes".into());
    add(
        "cache-on-disk",
        if s.cache_on_disk { "yes" } else { "no" }.into(),
    );
    if s.cache_preset == "custom" {
        add(
            "demuxer-max-bytes",
            format!("{}MiB", s.custom_cache_max_mib),
        );
        add(
            "demuxer-max-back-bytes",
            format!("{}MiB", s.custom_cache_back_mib),
        );
        add("cache-secs", s.custom_cache_secs.to_string());
        add("demuxer-readahead-secs", s.custom_cache_secs.to_string());
    } else {
        let (max, back, secs, _) = preset_values(&s.cache_preset);
        add("demuxer-max-bytes", max.into());
        add("demuxer-max-back-bytes", back.into());
        add("cache-secs", secs.to_string());
        add("demuxer-readahead-secs", secs.to_string());
    }

    // No subtitles by default when the audio language is already the one being read (French movie, French subtitles).
    add("subs-with-matching-audio", "no".into());
    if let Some(list) = comma_list(&s.audio_language, &system_languages) {
        add("alang", list);
    }
    if let Some(list) = comma_list(&s.subtitle_language, &system_languages) {
        add("slang", list);
    }

    add(
        "sub-font-size",
        match s.subtitle_size.as_str() {
            "xsmall" => "32",
            "small" => "42",
            "large" => "72",
            _ => "55",
        }
        .into(),
    );
    add(
        "sub-color",
        match s.subtitle_color.as_str() {
            "yellow" => "#FFFF00",
            "green" => "#7CFC00",
            _ => "#FFFFFF",
        }
        .into(),
    );
    match s.subtitle_background.as_str() {
        "black" => {
            add("sub-border-style", "background-box".into());
            add("sub-back-color", "#FF000000".into());
        }
        "translucent" => {
            add("sub-border-style", "background-box".into());
            add("sub-back-color", "#99000000".into());
        }
        _ => {}
    }
    add(
        "audio-channels",
        if s.audio_channels == "stereo" {
            "stereo"
        } else {
            "auto"
        }
        .into(),
    );
    add_night_mode(&s, &mut add);
    if s.audio_passthrough && !s.night_mode {
        // Only the formats an amplifier receives over HDMI / optical: TrueHD (and its Atmos) cannot be passed
        // through on macOS, it is decoded (its 7.1 base) like the others.
        add("audio-spdif", "ac3,eac3,dts".into());
    }
    if s.smooth_motion {
        add("video-sync", "display-resample".into());
        add("interpolation", "yes".into());
        add("tscale", "oversample".into());
    }
    // HDR: the app sets the output (real HDR or SDR) for each video, depending on the display (see the player).
    // Converted to SDR, the brightest parts keep their detail.
    add("tone-mapping", "bt.2390".into());
    add("hdr-compute-peak", "yes".into());
    add("msg-level", format!("all={}", mpv_log_level(&s.log_level)));

    let mut result: Vec<MpvOption> = options
        .into_iter()
        .map(|(name, value)| MpvOption { name, value })
        .collect();
    // "custom" preset: the validated options replace the values above (invalid ones are ignored).
    if s.cache_preset == "custom"
        && let Ok(custom) = validate_custom_mpv_options(s.custom_mpv_options.clone())
    {
        for option in custom {
            result.retain(|o| o.name != option.name);
            result.push(option);
        }
    }
    result
}

/// Settings file of an application profile (a single one for the whole installation).
#[derive(uniffi::Object)]
pub struct SettingsStore {
    path: PathBuf,
    lock: Mutex<()>,
}

#[uniffi::export]
impl SettingsStore {
    #[uniffi::constructor]
    pub fn new(dir: &str) -> Self {
        Self {
            path: PathBuf::from(dir).join(FILE_NAME),
            lock: Mutex::new(()),
        }
    }

    /// Saved settings, or default values if there is nothing or if the file is unreadable.
    /// An unreadable file is set aside (`settings.json.corrupt`) instead of being lost.
    pub fn load(&self) -> AppSettings {
        let _guard = self.lock.lock().unwrap_or_else(|e| e.into_inner());
        let Ok(data) = std::fs::read_to_string(&self.path) else {
            return AppSettings::default();
        };
        match serde_json::from_str::<AppSettings>(&data) {
            Ok(settings) => settings.sanitized(),
            Err(_) => {
                let _ = std::fs::rename(&self.path, self.path.with_extension("json.corrupt"));
                AppSettings::default()
            }
        }
    }

    /// Saves (after validation) and returns the values actually kept.
    pub fn save(&self, settings: AppSettings) -> Result<AppSettings, JellyfinError> {
        let _guard = self.lock.lock().unwrap_or_else(|e| e.into_inner());
        let clean = settings.sanitized();
        if let Some(dir) = self.path.parent() {
            std::fs::create_dir_all(dir).map_err(|e| JellyfinError::Storage(e.to_string()))?;
        }
        let json = serde_json::to_string_pretty(&clean)
            .map_err(|e| JellyfinError::Storage(e.to_string()))?;
        // Write to a temporary file then rename: never a half-written file.
        let tmp = self.path.with_extension("json.tmp");
        std::fs::write(&tmp, json).map_err(|e| JellyfinError::Storage(e.to_string()))?;
        std::fs::rename(&tmp, &self.path).map_err(|e| JellyfinError::Storage(e.to_string()))?;
        Ok(clean)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp(name: &str) -> String {
        std::env::temp_dir()
            .join(format!("jn_settings_{name}_{}", uuid::Uuid::new_v4()))
            .to_string_lossy()
            .into_owned()
    }

    fn get<'a>(options: &'a [MpvOption], name: &str) -> Option<&'a str> {
        options
            .iter()
            .find(|o| o.name == name)
            .map(|o| o.value.as_str())
    }

    #[test]
    fn defaults_match_the_spec() {
        let s = AppSettings::default();
        assert_eq!((s.skip_back_seconds, s.skip_forward_seconds), (10, 10));
        assert!(s.auto_play_next && s.hardware_decoding);
        assert_eq!(s.cache_preset, "normal");
        assert_eq!(s.image_cache_limit_mb, 1024);
        assert_eq!(s.log_level, "info");
        assert_eq!(
            (
                s.download_connections,
                s.download_concurrent,
                s.download_retries
            ),
            (4, 2, 5)
        );
        assert_eq!(
            (s.download_bandwidth_kbps, s.download_subtitles.as_str()),
            (0, "preferred")
        );
        assert!(!s.delete_after_watched);
        let wild = AppSettings {
            download_connections: 99,
            download_concurrent: 0,
            ..AppSettings::default()
        }
        .sanitized();
        assert_eq!(
            (wild.download_connections, wild.download_concurrent),
            (16, 1)
        );
    }

    #[test]
    fn save_then_load_round_trips_and_clamps_values() {
        let dir = temp("rt");
        let store = SettingsStore::new(&dir);
        assert_eq!(store.load(), AppSettings::default());

        let mut s = AppSettings::default();
        s.skip_forward_seconds = 30;
        s.cache_preset = "high".into();
        s.skip_back_seconds = 9999;
        s.log_level = "chatty".into();
        let saved = store.save(s).unwrap();
        assert_eq!(saved.skip_back_seconds, 120);
        assert_eq!(saved.player_volume, 100, "default volume");
        assert_eq!(saved.log_level, "info");
        assert_eq!(store.load(), saved);
        assert_eq!(store.load().skip_forward_seconds, 30);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn corrupt_file_falls_back_to_defaults_and_is_kept_aside() {
        let dir = temp("corrupt");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(PathBuf::from(&dir).join(FILE_NAME), "{not json").unwrap();
        let store = SettingsStore::new(&dir);
        assert_eq!(store.load(), AppSettings::default());
        assert!(PathBuf::from(&dir).join("settings.json.corrupt").exists());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn partial_file_keeps_defaults_for_missing_fields() {
        let dir = temp("partial");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            PathBuf::from(&dir).join(FILE_NAME),
            r#"{"skip_back_seconds": 5}"#,
        )
        .unwrap();
        let loaded = SettingsStore::new(&dir).load();
        assert_eq!(loaded.skip_back_seconds, 5);
        assert_eq!(loaded.skip_forward_seconds, 10);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn presets_match_the_spec_values() {
        for (preset, max, back, secs, mem) in [
            ("low", "50MiB", "20MiB", "30", 70),
            ("normal", "150MiB", "50MiB", "120", 200),
            ("high", "500MiB", "150MiB", "600", 650),
        ] {
            let mut s = AppSettings::default();
            s.cache_preset = preset.into();
            let o = mpv_options(s, vec![]);
            assert_eq!(get(&o, "demuxer-max-bytes"), Some(max));
            assert_eq!(get(&o, "demuxer-max-back-bytes"), Some(back));
            assert_eq!(get(&o, "cache-secs"), Some(secs));
            assert_eq!(cache_preset_memory_mib(preset.into()), mem);
        }
    }

    #[test]
    fn audio_and_motion_options_follow_the_settings() {
        let plain = mpv_options(AppSettings::default(), vec![]);
        assert_eq!(
            get(&plain, "audio-channels"),
            Some("auto"),
            "5.1 / 7.1 kept by default"
        );
        assert_eq!(get(&plain, "audio-spdif"), None);
        assert_eq!(get(&plain, "video-sync"), None);

        let mut s = AppSettings::default();
        s.audio_channels = "stereo".into();
        s.audio_passthrough = true;
        s.smooth_motion = true;
        let o = mpv_options(s, vec![]);
        assert_eq!(get(&o, "audio-channels"), Some("stereo"));
        assert_eq!(get(&o, "audio-spdif"), Some("ac3,eac3,dts"));
        assert_eq!(get(&o, "video-sync"), Some("display-resample"));
        assert_eq!(get(&o, "interpolation"), Some("yes"));

        let mut odd = AppSettings::default();
        odd.hdr_mode = "maybe".into();
        odd.audio_channels = "9.1".into();
        let odd = odd.sanitized();
        assert_eq!(odd.hdr_mode, "auto");
        assert_eq!(odd.audio_channels, "auto");
    }

    #[test]
    fn options_follow_hardware_languages_and_subtitle_style() {
        let mut s = AppSettings::default();
        s.hardware_decoding = false;
        s.audio_language = "ja".into();
        s.subtitle_size = "large".into();
        s.subtitle_background = "black".into();
        s.cache_on_disk = true;
        let o = mpv_options(s, vec!["fr".into(), "ja".into()]);
        assert_eq!(get(&o, "hwdec"), Some("no"));
        assert_eq!(
            get(&o, "alang"),
            Some("ja,fr"),
            "chosen language first, without duplicates"
        );
        assert_eq!(get(&o, "slang"), Some("fr,ja"));
        assert_eq!(get(&o, "sub-font-size"), Some("72"));
        let mut tiny = AppSettings::default();
        tiny.subtitle_size = "xsmall".into();
        let t = mpv_options(tiny.sanitized(), vec![]);
        assert_eq!(get(&t, "sub-font-size"), Some("32"));
        assert_eq!(get(&o, "sub-border-style"), Some("background-box"));
        assert_eq!(get(&o, "cache-on-disk"), Some("yes"));

        let none = mpv_options(AppSettings::default(), vec![]);
        assert_eq!(
            get(&none, "alang"),
            None,
            "no known language: mpv chooses by itself"
        );
        assert_eq!(get(&none, "sub-border-style"), None);
    }

    #[test]
    fn custom_options_override_only_with_the_custom_preset_and_only_if_allowed() {
        let mut s = AppSettings::default();
        s.custom_mpv_options = "demuxer-max-bytes=1GiB\n# comment\ncache-secs=900".into();
        let normal = mpv_options(s.clone(), vec![]);
        assert_eq!(
            get(&normal, "demuxer-max-bytes"),
            Some("150MiB"),
            "ignored outside the custom preset"
        );
        s.cache_preset = "custom".into();
        let custom = mpv_options(s, vec![]);
        assert_eq!(get(&custom, "demuxer-max-bytes"), Some("1GiB"));
        assert_eq!(get(&custom, "cache-secs"), Some("900"));
        assert_eq!(custom.iter().filter(|o| o.name == "cache-secs").count(), 1);
    }

    #[test]
    fn custom_preset_uses_the_slider_values_and_reports_memory() {
        let mut s = AppSettings::default();
        s.cache_preset = "custom".into();
        s.custom_cache_max_mib = 300;
        s.custom_cache_back_mib = 100;
        s.custom_cache_secs = 240;
        let o = mpv_options(s.clone(), vec![]);
        assert_eq!(get(&o, "demuxer-max-bytes"), Some("300MiB"));
        assert_eq!(get(&o, "demuxer-max-back-bytes"), Some("100MiB"));
        assert_eq!(get(&o, "cache-secs"), Some("240"));
        assert_eq!(settings_cache_memory_mib(s.clone()), 400);
        s.custom_cache_max_mib = 999_999;
        assert_eq!(s.sanitized().custom_cache_max_mib, 4096);
        assert_eq!(settings_cache_memory_mib(AppSettings::default()), 200);
    }

    fn sound(night: bool) -> AppSettings {
        AppSettings {
            night_mode: night,
            audio_passthrough: true,
            ..Default::default()
        }
    }

    #[test]
    fn voices_stand_out_where_there_is_a_centre_channel() {
        let filter = |voices: &str, night, channels: &str| {
            audio_filter(sound(night), voices.into(), channels.into())
        };
        assert_eq!(filter("off", false, "5.1"), "", "nothing asked");
        assert_eq!(filter("loud", false, "5.1"), "", "not a choice");
        assert_eq!(filter("strong", false, ""), "", "not known yet");
        assert_eq!(
            filter("strong", false, "5.1(side)"),
            "lavfi=[pan=5.1(side)|c0=0.35*c0+0.45*c2|c1=0.35*c1+0.45*c2|c2=1.00*c2|c3=0.25*c3|c4=0.35*c4|c5=0.35*c5,\
             equalizer=f=2600:t=o:w=2:g=3.0]"
        );
        assert!(filter("light", false, "7.1").contains("c7=0.60*c7"));
        let night = filter("off", true, "5.1");
        assert!(
            night.contains("c0=0.75*c0|") && night.contains("c2=1.00*c2|c3=0.30*c3"),
            "{night}"
        );
        assert!(
            filter("off", true, "5.0").contains("c3=0.75*c3"),
            "no bass channel in 5.0"
        );
        // Without a centre channel ("quad" has none: its third one is behind), nothing pretends to work.
        for channels in ["mono", "stereo", "quad", "2.1"] {
            assert_eq!(filter("strong", false, channels), "");
            assert!(!has_voice_channel(channels));
        }
        assert!(has_voice_channel("5.1(side)"));
        assert!(filter("off", true, "stereo").contains("g=-9"));
    }

    /// Chosen for one video and saved by a former version, it would come back with every video.
    #[test]
    fn voices_saved_by_a_former_version_are_forgotten() {
        let old: AppSettings =
            serde_json::from_str(r#"{"dialogue_boost":"strong","player_volume":70}"#).unwrap();
        assert_eq!(old.player_volume, 70);
        assert!(!serde_json::to_string(&old).unwrap().contains("dialogue"));
    }

    #[test]
    fn a_changed_sound_is_not_sent_as_it_is_to_the_amplifier() {
        let value = |night, voices: &str, name: &str| {
            sound_options(sound(night), voices.into())
                .into_iter()
                .find(|o| o.name == name)
                .map(|o| o.value)
        };
        assert_eq!(
            value(false, "off", "audio-spdif").as_deref(),
            Some("ac3,eac3,dts")
        );
        assert_eq!(value(false, "light", "audio-spdif").as_deref(), Some(""));
        assert_eq!(value(true, "off", "ad-lavc-ac3drc").as_deref(), Some("1"));
        assert_eq!(
            value(false, "off", "ad-lavc-o").as_deref(),
            Some(""),
            "back to normal during the playback"
        );
        let odd = AppSettings {
            ask_still_watching_after: 500,
            music_repeat: "twice".into(),
            download_next_episodes: 99,
            ..Default::default()
        }
        .sanitized();
        assert_eq!(
            (odd.music_repeat.as_str(), odd.download_next_episodes),
            ("off", 10)
        );
        assert_eq!(odd.ask_still_watching_after, 20);
    }

    #[test]
    fn dangerous_or_malformed_custom_options_are_refused() {
        for bad in [
            "script=/tmp/x.lua",
            "input-ipc-server=/tmp/s",
            "run=ls",
            "no equals sign",
            "cache-secs=",
            "--include=x",
        ] {
            assert!(
                matches!(
                    validate_custom_mpv_options(bad.into()),
                    Err(JellyfinError::InvalidInput(_))
                ),
                "{bad}"
            );
        }
        assert_eq!(
            validate_custom_mpv_options("--hr-seek=yes".into())
                .unwrap()
                .len(),
            1
        );
    }
}
