//! Plain data types shared with Swift.

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum CoreError {
    #[error("Database error: {0}")]
    Database(String),
    #[error("File error: {0}")]
    Io(String),
    #[error("This file isn't a readable audio file: {0}")]
    UnreadableAudio(String),
    #[error("Not found: {0}")]
    NotFound(String),
    #[error("{0}")]
    Invalid(String),
}

impl From<rusqlite::Error> for CoreError {
    fn from(e: rusqlite::Error) -> Self {
        CoreError::Database(e.to_string())
    }
}
impl From<std::io::Error> for CoreError {
    fn from(e: std::io::Error) -> Self {
        CoreError::Io(e.to_string())
    }
}

pub type Result<T> = std::result::Result<T, CoreError>;

/// One imported song.
///
/// `file_path` and `artwork` are relative to the data directory,
/// because iOS changes the absolute container path between installs.
#[derive(Debug, Clone, Default, PartialEq, uniffi::Record)]
pub struct Track {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub artist_id: String,
    pub album: String,
    pub album_id: String,
    pub album_artist: String,
    pub genre: String,
    pub year: Option<u32>,
    pub track_no: Option<u32>,
    pub disc_no: Option<u32>,
    pub duration_ms: u64,
    pub artwork: Option<String>,
    pub file_path: String,
    pub format: String,
    pub bitrate_kbps: Option<u32>,
    pub sample_rate: Option<u32>,
    pub liked: bool,
    pub play_count: u32,
    pub added_at: i64,
}

#[derive(Debug, Clone, Default, PartialEq, uniffi::Record)]
pub struct Album {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub artist_id: String,
    pub artwork: Option<String>,
    pub year: Option<u32>,
    pub track_count: u32,
    pub saved: bool,
}

#[derive(Debug, Clone, Default, PartialEq, uniffi::Record)]
pub struct Artist {
    pub id: String,
    pub name: String,
    pub artwork: Option<String>,
    pub track_count: u32,
    pub saved: bool,
}

#[derive(Debug, Clone, Default, PartialEq, uniffi::Record)]
pub struct Playlist {
    pub id: String,
    pub name: String,
    pub track_count: u32,
    pub duration_ms: u64,
    /// Up to four covers, for a mosaic.
    pub artworks: Vec<String>,
    pub updated_at: i64,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicCollection {
    pub id: String,
    pub name: String,
    pub albums: Vec<Album>,
    pub playlists: Vec<Playlist>,
}

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Enum)]
pub enum CollectionItemKind {
    Album,
    Playlist,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct Genre {
    pub name: String,
    pub track_count: u32,
    pub artwork: Option<String>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum LibraryScope {
    All,
    Liked,
    Album { id: String },
    Artist { id: String },
    Playlist { id: String },
    Genre { name: String },
}

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Enum)]
pub enum TrackSort {
    /// Playlist order, disc and track number, or newest first, by scope.
    Natural,
    Title,
    Artist,
    RecentlyAdded,
    MostPlayed,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ImportResult {
    pub track: Track,
    pub duplicate: bool,
}

/// Maps a file's original path to the track it became, to resolve playlists.
#[derive(Debug, Clone, uniffi::Record)]
pub struct ImportedFile {
    pub original_path: String,
    pub track_id: String,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct PlaylistImportResult {
    pub playlist_id: String,
    pub matched: u32,
    pub missing: Vec<String>,
}

#[derive(Debug, Clone, Default, uniffi::Record)]
pub struct MetadataEdit {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_artist: String,
    pub genre: String,
    pub year: Option<u32>,
    pub track_no: Option<u32>,
    pub disc_no: Option<u32>,
}

#[derive(Debug, Clone, Default, PartialEq, uniffi::Record)]
pub struct SearchResults {
    pub tracks: Vec<Track>,
    pub albums: Vec<Album>,
    pub artists: Vec<Artist>,
    pub playlists: Vec<Playlist>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct Mix {
    pub id: String,
    pub title: String,
    pub subtitle: String,
    pub tracks: Vec<Track>,
}

#[derive(Debug, Clone, Default, PartialEq, uniffi::Record)]
pub struct StorageUsage {
    pub imported_bytes: u64,
    pub artwork_bytes: u64,
}
