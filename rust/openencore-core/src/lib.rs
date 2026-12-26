//! OpenEncore's core: library, search, metadata, queue and recommendations. All
//! state lives in one SQLite file on the device, and nothing here uses a network.
//!
//! Audio stays in Swift; everything here is synchronous.

mod db;
mod library;
mod metadata;
mod models;
mod queue;
mod recommend;
mod search;
mod util;

pub use models::*;
pub use queue::{QueueEntry, QueueSnapshot, RepeatMode};

use rusqlite::Connection;
use std::{
    fs,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, MutexGuard},
    time::{SystemTime, UNIX_EPOCH},
};

uniffi::setup_scaffolding!();

struct Inner {
    db: Connection,
    queue: queue::Queue,
}

#[derive(uniffi::Object)]
pub struct Core {
    root: PathBuf,
    inner: Mutex<Inner>,
}

fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis() as i64)
}

fn seed() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(1, |d| d.as_nanos() as u64)
}

impl Core {
    fn lock(&self) -> MutexGuard<'_, Inner> {
        // A panic in another call can't leave SQLite half-written, so carry on.
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn snapshot(&self, i: &Inner) -> Result<QueueSnapshot> {
        let ids: Vec<String> = i.queue.entries.iter().map(|e| e.track.clone()).collect();
        let tracks = library::tracks_by_ids(&i.db, &ids)?;
        let position = db::get_setting(&i.db, "queue.position")?.and_then(|p| p.parse().ok()).unwrap_or(0);
        Ok(QueueSnapshot {
            entries: i
                .queue
                .entries
                .iter()
                .filter_map(|e| Some(QueueEntry { entry_id: e.id, track: tracks.get(&e.track)?.clone() }))
                .collect(),
            current_index: i.queue.current.map(|c| c as u32),
            shuffle: i.queue.shuffle,
            repeat: i.queue.repeat,
            position_ms: position,
        })
    }

    /// Runs a queue change, then saves the queue.
    fn edit_queue(&self, f: impl FnOnce(&mut Inner) -> Result<()>) -> Result<QueueSnapshot> {
        let mut i = self.lock();
        f(&mut i)?;
        let json = i.queue.to_json();
        db::set_setting(&i.db, "queue", &json)?;
        self.snapshot(&i)
    }
}

#[uniffi::export]
impl Core {
    /// `data_dir` holds the whole library.
    #[uniffi::constructor]
    pub fn new(data_dir: String) -> Result<Arc<Self>> {
        let root = PathBuf::from(data_dir);
        for d in ["Media/Imported", "Artwork"] {
            fs::create_dir_all(root.join(d))?;
        }
        let db = db::open(&root.join("library.sqlite"))?;
        let mut queue = db::get_setting(&db, "queue")?.and_then(|q| queue::Queue::from_json(&q)).unwrap_or_default();
        let ids: Vec<String> = queue.entries.iter().map(|e| e.track.clone()).collect();
        let known = library::tracks_by_ids(&db, &ids)?;
        queue.retain(|t| known.contains_key(t));
        Ok(Arc::new(Core { root, inner: Mutex::new(Inner { db, queue }) }))
    }

    // MARK: Library

    /// Adds a private copy of an audio file; the copy is moved or removed.
    pub fn import_file(&self, staged_path: String, original_name: String) -> Result<ImportResult> {
        library::import_file(&mut self.lock().db, &self.root, Path::new(&staged_path), &original_name, now())
    }
    pub fn import_playlist(&self, name: String, contents: String, files: Vec<ImportedFile>) -> Result<PlaylistImportResult> {
        library::import_playlist(&mut self.lock().db, &name, &contents, &files, now())
    }
    pub fn tracks(&self, scope: LibraryScope, sort: TrackSort) -> Result<Vec<Track>> {
        library::tracks(&self.lock().db, &scope, sort)
    }
    pub fn track(&self, id: String) -> Result<Track> {
        db::track(&self.lock().db, &id)
    }
    pub fn albums(&self) -> Result<Vec<Album>> {
        library::albums_where(&self.lock().db, "ORDER BY title COLLATE NOCASE", [])
    }
    pub fn artists(&self) -> Result<Vec<Artist>> {
        library::artists_where(&self.lock().db, "ORDER BY name COLLATE NOCASE", [])
    }
    pub fn artist_albums(&self, artist_id: String) -> Result<Vec<Album>> {
        library::albums_where(&self.lock().db, "WHERE artist_id = ?1 ORDER BY year DESC, title COLLATE NOCASE", [artist_id])
    }
    pub fn genres(&self) -> Result<Vec<Genre>> {
        library::genres(&self.lock().db)
    }
    pub fn update_metadata(&self, track_id: String, edit: MetadataEdit) -> Result<Track> {
        library::update_metadata(&self.lock().db, &track_id, &edit)
    }
    pub fn set_artwork(&self, track_id: String, image: Vec<u8>) -> Result<Track> {
        library::set_artwork(&self.lock().db, &self.root, &track_id, &image)
    }
    /// Deletes a track and its file, and takes it out of the queue.
    pub fn delete_track(&self, track_id: String) -> Result<QueueSnapshot> {
        self.edit_queue(|i| {
            library::delete_track(&i.db, &self.root, &track_id)?;
            i.queue.retain(|t| t != track_id);
            Ok(())
        })
    }
    pub fn duplicates(&self) -> Result<Vec<Vec<Track>>> {
        library::duplicates(&self.lock().db)
    }
    pub fn set_liked(&self, track_id: String, liked: bool) -> Result<Track> {
        library::set_liked(&self.lock().db, &track_id, liked, now())
    }
    pub fn set_album_saved(&self, album_id: String, saved: bool) -> Result<()> {
        library::set_album_saved(&self.lock().db, &album_id, saved, now())
    }
    pub fn set_artist_saved(&self, artist_id: String, saved: bool) -> Result<()> {
        library::set_artist_saved(&self.lock().db, &artist_id, saved, now())
    }
    // MARK: Playlists and collections

    pub fn playlists(&self) -> Result<Vec<Playlist>> {
        library::playlists_where(&self.lock().db, "", [])
    }
    pub fn create_playlist(&self, name: String) -> Result<String> {
        library::create_playlist(&self.lock().db, &name, now())
    }
    pub fn rename_playlist(&self, id: String, name: String) -> Result<()> {
        library::rename_playlist(&self.lock().db, &id, &name, now())
    }
    pub fn delete_playlist(&self, id: String) -> Result<()> {
        let i = self.lock();
        i.db.execute("DELETE FROM collection_items WHERE kind = 'playlist' AND ref_id = ?1", [&id])?;
        i.db.execute("DELETE FROM playlists WHERE id = ?1", [&id])?;
        Ok(())
    }
    pub fn add_to_playlist(&self, id: String, track_ids: Vec<String>) -> Result<u32> {
        library::add_to_playlist(&mut self.lock().db, &id, &track_ids, now())
    }
    pub fn set_playlist_tracks(&self, id: String, track_ids: Vec<String>) -> Result<()> {
        library::set_playlist_tracks(&mut self.lock().db, &id, &track_ids, now())
    }
    pub fn collections(&self) -> Result<Vec<MusicCollection>> {
        library::collections(&self.lock().db)
    }
    pub fn create_collection(&self, name: String) -> Result<String> {
        library::create_collection(&self.lock().db, &name, now())
    }
    pub fn delete_collection(&self, id: String) -> Result<()> {
        self.lock().db.execute("DELETE FROM collections WHERE id = ?1", [id])?;
        Ok(())
    }
    pub fn set_collection_item(&self, id: String, kind: CollectionItemKind, ref_id: String, present: bool) -> Result<()> {
        library::set_collection_item(&self.lock().db, &id, kind, &ref_id, present)
    }

    // MARK: Search

    pub fn search(&self, query: String, limit: u32) -> Result<SearchResults> {
        search::search(&self.lock().db, &query, limit)
    }
    pub fn add_recent_search(&self, query: String) -> Result<()> {
        search::add_recent(&self.lock().db, &query, now())
    }
    pub fn recent_searches(&self) -> Result<Vec<String>> {
        search::recent(&self.lock().db)
    }
    pub fn clear_recent_searches(&self) -> Result<()> {
        self.lock().db.execute("DELETE FROM recent_searches", [])?;
        Ok(())
    }

    // MARK: Queue

    pub fn queue(&self) -> Result<QueueSnapshot> {
        self.snapshot(&self.lock())
    }
    /// Starts a new queue. A `shuffle` of None keeps the current setting.
    pub fn queue_set(&self, track_ids: Vec<String>, start: Option<u32>, shuffle: Option<bool>) -> Result<QueueSnapshot> {
        self.edit_queue(|i| {
            if let Some(s) = shuffle {
                i.queue.shuffle = s;
            }
            i.queue.set(track_ids, start.map(|s| s as usize), seed());
            db::set_setting(&i.db, "queue.position", "0")
        })
    }
    pub fn queue_play_next(&self, track_ids: Vec<String>) -> Result<QueueSnapshot> {
        self.edit_queue(|i| {
            i.queue.play_next(track_ids);
            Ok(())
        })
    }
    pub fn queue_append(&self, track_ids: Vec<String>) -> Result<QueueSnapshot> {
        self.edit_queue(|i| {
            i.queue.append(track_ids);
            Ok(())
        })
    }
    pub fn queue_move(&self, from: u32, to: u32) -> Result<QueueSnapshot> {
        self.edit_queue(|i| {
            i.queue.move_entry(from as usize, to as usize);
            Ok(())
        })
    }
    pub fn queue_remove(&self, entry_id: u64) -> Result<QueueSnapshot> {
        self.edit_queue(|i| {
            i.queue.remove(entry_id);
            Ok(())
        })
    }
    pub fn queue_clear_upcoming(&self) -> Result<QueueSnapshot> {
        self.edit_queue(|i| {
            i.queue.clear_upcoming();
            Ok(())
        })
    }
    pub fn queue_jump(&self, entry_id: u64) -> Result<QueueSnapshot> {
        self.edit_queue(|i| {
            if let Some(n) = i.queue.entries.iter().position(|e| e.id == entry_id) {
                i.queue.current = Some(n);
            }
            Ok(())
        })
    }
    pub fn queue_set_shuffle(&self, on: bool) -> Result<QueueSnapshot> {
        self.edit_queue(|i| {
            i.queue.set_shuffle(on, seed());
            Ok(())
        })
    }
    pub fn queue_set_repeat(&self, mode: RepeatMode) -> Result<QueueSnapshot> {
        self.edit_queue(|i| {
            i.queue.repeat = mode;
            Ok(())
        })
    }
    /// What follows an entry (by default the current one), without moving.
    /// `unattended` means it ended by itself, so "repeat one" applies.
    pub fn queue_peek_next(&self, after: Option<u64>, unattended: bool) -> Result<Option<QueueEntry>> {
        let i = self.lock();
        let from = after.and_then(|id| i.queue.entries.iter().position(|e| e.id == id)).or(i.queue.current);
        let Some(e) = i.queue.next_index(from, unattended).and_then(|n| i.queue.entries.get(n)) else { return Ok(None) };
        Ok(Some(QueueEntry { entry_id: e.id, track: db::track(&i.db, &e.track)? }))
    }
    pub fn queue_peek_previous(&self) -> Result<Option<QueueEntry>> {
        let i = self.lock();
        let Some(e) = i.queue.previous_index().and_then(|n| i.queue.entries.get(n)) else { return Ok(None) };
        Ok(Some(QueueEntry { entry_id: e.id, track: db::track(&i.db, &e.track)? }))
    }
    pub fn queue_save_position(&self, position_ms: u64) -> Result<()> {
        db::set_setting(&self.lock().db, "queue.position", &position_ms.to_string())
    }

    // MARK: History and recommendations

    /// Returns whether it was long enough to count as a play.
    pub fn record_play(&self, track_id: String, listened_ms: u64, completed: bool) -> Result<bool> {
        recommend::record_play(&self.lock().db, &track_id, listened_ms, completed, now())
    }
    pub fn recently_played(&self, limit: u32) -> Result<Vec<Track>> {
        recommend::recently_played(&self.lock().db, limit)
    }
    pub fn favorite_albums(&self, limit: u32) -> Result<Vec<Album>> {
        recommend::favorite_albums(&self.lock().db, limit)
    }
    pub fn recommendations(&self, limit: u32) -> Result<Vec<Track>> {
        recommend::recommendations(&self.lock().db, now(), limit)
    }
    pub fn daily_mixes(&self) -> Result<Vec<Mix>> {
        recommend::daily_mixes(&self.lock().db, now())
    }
    pub fn mix_from(&self, track_id: String, limit: u32) -> Result<Vec<Track>> {
        recommend::mix_from(&self.lock().db, &track_id, now(), limit)
    }
    pub fn clear_history(&self) -> Result<()> {
        let i = self.lock();
        i.db.execute_batch("DELETE FROM history; UPDATE tracks SET play_count = 0, last_played = NULL;")?;
        Ok(())
    }

    pub fn storage_usage(&self) -> Result<StorageUsage> {
        Ok(StorageUsage {
            imported_bytes: library::dir_size(self.root.join("Media/Imported")),
            artwork_bytes: library::dir_size(self.root.join("Artwork")),
        })
    }

    // MARK: Settings

    pub fn setting(&self, key: String) -> Result<Option<String>> {
        db::get_setting(&self.lock().db, &key)
    }
    pub fn set_setting(&self, key: String, value: String) -> Result<()> {
        db::set_setting(&self.lock().db, &key, &value)
    }
}
