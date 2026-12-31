//! Pictures shown above the seek bar ("trickplay" in Jellyfin).
//!
//! The server takes one thumbnail every few seconds and groups them into sheets (10 × 10 by default). To show the
//! picture of an instant: find its thumbnail, the sheet that holds it, and the rectangle to cut out of that sheet.

use serde::Deserialize;
use std::collections::BTreeMap;

/// Thumbnail width wanted, in pixels: the preview is about 240 points wide.
const WANTED_WIDTH: u32 = 320;

/// How the thumbnails of a file are laid out on their sheets.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TrickplayInfo {
    /// File (media source) the thumbnails were taken from.
    pub source_id: String,
    /// Size of one thumbnail, in pixels.
    pub width: u32,
    pub height: u32,
    /// Thumbnails per row and per column of a sheet.
    pub columns: u32,
    pub rows: u32,
    /// Number of thumbnails, all sheets together.
    pub count: u32,
    /// Time between two thumbnails.
    pub interval_ms: u32,
}

/// Where the thumbnail of an instant is: a rectangle of a sheet, in pixels from its top left corner.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct TrickplayTile {
    pub sheet: u32,
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
}

/// Thumbnail to show for a position. Past the last one (end credits cut short), the last one.
#[uniffi::export]
pub fn trickplay_tile(info: &TrickplayInfo, position_ms: u64) -> Option<TrickplayTile> {
    let per_sheet = info.columns.checked_mul(info.rows).filter(|n| *n > 0)?;
    let last = info.count.checked_sub(1)?;
    let wanted = position_ms.checked_div(u64::from(info.interval_ms))?;
    let index = u32::try_from(wanted).unwrap_or(u32::MAX).min(last);
    let place = index % per_sheet;
    Some(TrickplayTile {
        sheet: index / per_sheet,
        x: (place % info.columns).checked_mul(info.width)?,
        y: (place / info.columns).checked_mul(info.height)?,
        width: info.width,
        height: info.height,
    })
}

/// Thumbnails of one width, as described by the server.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "PascalCase")]
pub(crate) struct ServerTrickplay {
    #[serde(default)]
    width: u32,
    #[serde(default)]
    height: u32,
    #[serde(default)]
    tile_width: u32,
    #[serde(default)]
    tile_height: u32,
    #[serde(default)]
    thumbnail_count: u32,
    #[serde(default)]
    interval: u32,
}

/// `Trickplay` field of an item: file identifier → width → thumbnails.
pub(crate) type TrickplayManifest = BTreeMap<String, Option<BTreeMap<String, ServerTrickplay>>>;

/// Thumbnails to use for a file (`source_id`: the version played). Another version never lends its own: an extended
/// cut does not show the same picture at the same time.
pub(crate) fn choose_trickplay(
    manifest: &TrickplayManifest,
    source_id: &str,
) -> Option<TrickplayInfo> {
    let widths = manifest.get(source_id)?;
    let usable: Vec<&ServerTrickplay> = widths
        .as_ref()?
        .values()
        .filter(|t| {
            [
                t.width,
                t.height,
                t.tile_width,
                t.tile_height,
                t.thumbnail_count,
                t.interval,
            ]
            .iter()
            .all(|v| *v > 0)
        })
        .collect();
    // The smallest one that is sharp enough, otherwise the largest.
    let best = usable
        .iter()
        .filter(|t| t.width >= WANTED_WIDTH)
        .min_by_key(|t| t.width)
        .or_else(|| usable.iter().max_by_key(|t| t.width))?;
    Some(TrickplayInfo {
        source_id: source_id.to_string(),
        width: best.width,
        height: best.height,
        columns: best.tile_width,
        rows: best.tile_height,
        count: best.thumbnail_count,
        interval_ms: best.interval,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn info(count: u32) -> TrickplayInfo {
        TrickplayInfo {
            source_id: "film".into(),
            width: 320,
            height: 180,
            columns: 10,
            rows: 10,
            count,
            interval_ms: 10_000,
        }
    }

    fn at(count: u32, seconds: u64) -> (u32, u32, u32) {
        let tile = trickplay_tile(&info(count), seconds * 1000).unwrap();
        (tile.sheet, tile.x, tile.y)
    }

    #[test]
    fn an_instant_gives_a_rectangle_of_a_sheet() {
        assert_eq!(at(720, 0), (0, 0, 0));
        assert_eq!(at(720, 9), (0, 0, 0), "same thumbnail for 10 seconds");
        assert_eq!(at(720, 10), (0, 320, 0));
        assert_eq!(at(720, 100), (0, 0, 180), "next row");
        assert_eq!(at(720, 999), (0, 9 * 320, 9 * 180), "last of the sheet");
        assert_eq!(at(720, 1000), (1, 0, 0), "next sheet");
        assert_eq!(at(720, 3600), (3, 0, 6 * 180), "one hour: thumbnail 360");
    }

    #[test]
    fn after_the_last_thumbnail_the_last_one_is_kept() {
        assert_eq!(at(3, 5000), (0, 2 * 320, 0));
        assert_eq!(
            trickplay_tile(&info(3), u64::MAX).map(|t| t.x),
            Some(2 * 320)
        );
    }

    #[test]
    fn an_empty_description_gives_nothing() {
        assert_eq!(trickplay_tile(&info(0), 0), None);
        let mut broken = info(10);
        broken.interval_ms = 0;
        assert_eq!(trickplay_tile(&broken, 0), None);
        broken = info(10);
        broken.columns = 0;
        assert_eq!(trickplay_tile(&broken, 0), None);
        // Too large to be real: no thumbnail rather than a crash.
        broken = info(100);
        broken.width = 1_000_000_000;
        assert_eq!(trickplay_tile(&broken, 50_000), None);
        broken = info(100);
        broken.height = 1_000_000_000;
        assert_eq!(trickplay_tile(&broken, 990_000), None);
    }

    fn manifest(json: &str) -> TrickplayManifest {
        serde_json::from_str(json).unwrap()
    }

    const ENTRY: &str = r#""Height":90,"TileWidth":10,"TileHeight":10,"ThumbnailCount":50,"Interval":10000,"Bandwidth":1"#;

    #[test]
    fn the_width_is_the_smallest_sharp_enough() {
        let m = manifest(&format!(
            r#"{{"film":{{"160":{{"Width":160,{ENTRY}}},"640":{{"Width":640,{ENTRY}}},"320":{{"Width":320,{ENTRY}}}}}}}"#
        ));
        assert_eq!(choose_trickplay(&m, "film").unwrap().width, 320);
        let small = manifest(&format!(
            r#"{{"film":{{"120":{{"Width":120,{ENTRY}}},"160":{{"Width":160,{ENTRY}}}}}}}"#
        ));
        assert_eq!(choose_trickplay(&small, "film").unwrap().width, 160);
    }

    #[test]
    fn each_version_has_its_own_thumbnails() {
        let m = manifest(&format!(
            r#"{{"a-long":{{"320":{{"Width":320,{ENTRY}}}}},"film":{{"400":{{"Width":400,{ENTRY}}}}}}}"#
        ));
        let width = |source| choose_trickplay(&m, source).map(|i| i.width);
        assert_eq!(width("film"), Some(400));
        assert_eq!(width("a-long"), Some(320));
        assert_eq!(
            width("other"),
            None,
            "never the pictures of another version"
        );
    }

    #[test]
    fn missing_or_broken_thumbnails_are_ignored() {
        assert_eq!(choose_trickplay(&manifest("{}"), "film"), None);
        assert_eq!(
            choose_trickplay(&manifest(r#"{"film":null}"#), "film"),
            None
        );
        assert_eq!(
            choose_trickplay(&manifest(r#"{"film":{"320":{"Width":320}}}"#), "film"),
            None
        );
    }
}
