//! Tag, property and embedded-artwork extraction.

use lofty::{
    config::ParseOptions,
    file::{AudioFile, FileType, TaggedFileExt},
    picture::PictureType,
    probe::Probe,
    tag::{Accessor, ItemKey},
};
use std::path::Path;

use crate::models::{CoreError, Result};

#[derive(Debug, Default)]
pub struct Parsed {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_artist: String,
    pub genre: String,
    pub year: Option<u32>,
    pub track_no: Option<u32>,
    pub disc_no: Option<u32>,
    pub duration_ms: u64,
    pub format: String,
    pub bitrate_kbps: Option<u32>,
    pub sample_rate: Option<u32>,
    pub artwork: Option<Vec<u8>>,
}

fn clean(s: Option<impl AsRef<str>>) -> String {
    s.map(|s| s.as_ref().trim_matches(['\0', ' ', '\n', '\t']).to_string()).unwrap_or_default()
}

pub fn read(path: &Path, original_name: &str) -> Result<Parsed> {
    fn bad(e: impl std::fmt::Display) -> CoreError {
        CoreError::UnreadableAudio(e.to_string())
    }
    let file = Probe::open(path)
        .map_err(bad)?
        .options(ParseOptions::new())
        .guess_file_type()?
        .read()
        .map_err(bad)?;
    let props = file.properties();
    let mut p = Parsed {
        duration_ms: props.duration().as_millis() as u64,
        bitrate_kbps: props.audio_bitrate().or(props.overall_bitrate()).filter(|b| *b > 0),
        sample_rate: props.sample_rate(),
        format: match file.file_type() {
            FileType::Mpeg => "MP3",
            FileType::Aac => "AAC",
            FileType::Mp4 => "M4A",
            FileType::Flac => "FLAC",
            FileType::Wav => "WAV",
            FileType::Aiff => "AIFF",
            FileType::Opus => "Opus",
            FileType::Vorbis => "Ogg",
            _ => "Audio",
        }
        .to_string(),
        ..Default::default()
    };
    // A file can carry several tag types; take each field from the first that has it.
    let tags: Vec<_> = file.primary_tag().into_iter().chain(file.tags()).collect();
    for tag in &tags {
        let fill = |slot: &mut String, value: String| {
            if slot.is_empty() {
                *slot = value
            }
        };
        fill(&mut p.title, clean(tag.title()));
        fill(&mut p.artist, clean(tag.artist()));
        fill(&mut p.album, clean(tag.album()));
        fill(&mut p.genre, clean(tag.genre()));
        fill(&mut p.album_artist, clean(tag.get_string(ItemKey::AlbumArtist)));
        p.track_no = p.track_no.or(tag.track()).filter(|n| *n > 0);
        p.disc_no = p.disc_no.or(tag.disk()).filter(|n| *n > 0);
        if p.year.is_none() {
            p.year = [ItemKey::RecordingDate, ItemKey::Year, ItemKey::ReleaseDate, ItemKey::OriginalReleaseDate]
                .into_iter()
                .find_map(|k| tag.get_string(k)?.trim().get(..4)?.parse().ok())
                .filter(|y| *y > 0);
        }
        if p.artwork.is_none() {
            let pics = tag.pictures();
            p.artwork = pics
                .iter()
                .find(|x| x.pic_type() == PictureType::CoverFront)
                .or(pics.first())
                .map(|x| x.data().to_vec())
                .filter(|d| !d.is_empty());
        }
    }
    if p.title.is_empty() {
        let (artist, title, no) = from_file_name(original_name);
        p.title = title;
        if p.artist.is_empty() {
            p.artist = artist.unwrap_or_default();
        }
        p.track_no = p.track_no.or(no);
    }
    if p.artist.is_empty() {
        p.artist = if p.album_artist.is_empty() { "Unknown Artist".into() } else { p.album_artist.clone() };
    }
    Ok(p)
}

/// "03 - Artist - Title.mp3" → (Artist, Title, 3).
pub fn from_file_name(name: &str) -> (Option<String>, String, Option<u32>) {
    let base = name.rsplit(['/', '\\']).next().unwrap_or(name);
    let stem = base.rsplit_once('.').map_or(base, |(s, _)| s).replace('_', " ");
    let mut parts: Vec<&str> = stem.split(" - ").map(str::trim).filter(|s| !s.is_empty()).collect();
    let mut number = None;
    if parts.len() > 1 && parts[0].len() <= 3 {
        if let Ok(n) = parts[0].parse() {
            number = Some(n);
            parts.remove(0);
        }
    }
    match parts.len() {
        0 => (None, "Untitled".into(), number),
        1 => (None, parts[0].to_string(), number),
        _ => (Some(parts[0].to_string()), parts[1..].join(" - "), number),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn file_name_fallback() {
        assert_eq!(from_file_name("a/03 - Nina - Blue_Sky.mp3"), (Some("Nina".into()), "Blue Sky".into(), Some(3)));
        assert_eq!(from_file_name("demo.flac"), (None, "demo".into(), None));
        assert_eq!(from_file_name("1999.mp3"), (None, "1999".into(), None));
    }
}
