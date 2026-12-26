//! End-to-end tests over the exported API, with real audio bytes generated here.

use std::{fs, path::PathBuf, sync::Arc};
use openencore_core::*;

struct Env {
    dir: PathBuf,
    core: Arc<Core>,
}

impl Env {
    fn new(name: &str) -> Self {
        let dir = std::env::temp_dir().join(format!("openencore-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let core = Self::open(&dir);
        Env { dir, core }
    }
    fn open(dir: &std::path::Path) -> Arc<Core> {
        Core::new(dir.join("data").display().to_string()).unwrap()
    }
    fn wav(&self, name: &str, seconds: f32, tags: &[(&str, &str)]) -> String {
        let p = self.dir.join(name);
        fs::write(&p, wav(seconds, tags)).unwrap();
        p.display().to_string()
    }
    fn import(&self, title: &str, artist: &str, album: &str, genre: &str) -> Track {
        let p = self.wav("staged.wav", 1.0, &[("INAM", title), ("IART", artist), ("IPRD", album), ("IGNR", genre)]);
        self.core.import_file(p, format!("{title}.wav")).unwrap().track
    }
}
impl Drop for Env {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

/// A silent 8 kHz mono WAV with RIFF INFO tags.
fn wav(seconds: f32, tags: &[(&str, &str)]) -> Vec<u8> {
    let pcm = vec![0u8; (8000.0 * seconds) as usize * 2];
    let mut info = b"INFO".to_vec();
    for (k, v) in tags {
        let mut b = v.as_bytes().to_vec();
        b.push(0);
        info.extend(k.as_bytes());
        info.extend((b.len() as u32).to_le_bytes());
        if b.len() % 2 == 1 {
            b.push(0)
        }
        info.extend(b);
    }
    let mut body = b"WAVEfmt ".to_vec();
    body.extend(16u32.to_le_bytes());
    for (n, wide) in [(1u32, false), (1, false), (8000, true), (16000, true), (2, false), (16, false)] {
        if wide { body.extend(n.to_le_bytes()) } else { body.extend((n as u16).to_le_bytes()) }
    }
    for (id, d) in [(b"LIST", &info), (b"data", &pcm)] {
        body.extend(id);
        body.extend((d.len() as u32).to_le_bytes());
        body.extend(d);
    }
    let mut out = b"RIFF".to_vec();
    out.extend((body.len() as u32).to_le_bytes());
    out.extend(body);
    out
}

#[test]
fn import_reads_tags_stores_the_file_and_skips_duplicates() {
    let e = Env::new("import");
    let path = e.wav("a.wav", 2.0, &[("INAM", "Café"), ("IART", "Zoë"), ("IPRD", "First")]);
    let r = e.core.import_file(path.clone(), "a.wav".into()).unwrap();
    assert!(!r.duplicate);
    assert_eq!((r.track.title.as_str(), r.track.artist.as_str(), r.track.album.as_str()), ("Café", "Zoë", "First"));
    assert_eq!((r.track.duration_ms, r.track.format.as_str()), (2000, "WAV"));
    assert!(e.dir.join("data").join(&r.track.file_path).exists());
    assert!(!std::path::Path::new(&path).exists(), "the staged copy is moved, not left behind");

    let again = e.wav("b.wav", 2.0, &[("INAM", "Café"), ("IART", "Zoë"), ("IPRD", "First")]);
    assert!(e.core.import_file(again, "other name.wav".into()).unwrap().duplicate);
    assert_eq!(e.core.tracks(LibraryScope::All, TrackSort::Natural).unwrap().len(), 1);

    let junk = e.dir.join("junk.mp3");
    fs::write(&junk, b"not audio at all").unwrap();
    assert!(e.core.import_file(junk.display().to_string(), "junk.mp3".into()).is_err());
}

#[test]
fn untagged_files_use_their_names() {
    let e = Env::new("names");
    let p = e.wav("x.wav", 1.0, &[]);
    let t = e.core.import_file(p, "07 - Nina - Blue.wav".into()).unwrap().track;
    assert_eq!((t.title.as_str(), t.artist.as_str(), t.track_no), ("Blue", "Nina", Some(7)));
}

#[test]
fn search_is_instant_accent_blind_and_typo_tolerant() {
    let e = Env::new("search");
    e.import("Déjà Vu", "Beyoncé", "B'Day", "Pop");
    e.import("Blue in Green", "Miles Davis", "Kind of Blue", "Jazz");
    let titles = |q: &str| e.core.search(q.into(), 20).unwrap().tracks.into_iter().map(|t| t.title).collect::<Vec<_>>();
    assert_eq!(titles("deja"), ["Déjà Vu"]);
    assert_eq!(titles("beyonce de"), ["Déjà Vu"]);
    assert_eq!(titles("davs"), Vec::<String>::from(["Blue in Green".to_string()]), "one typo is forgiven");
    assert_eq!(titles("miles gre"), ["Blue in Green"]);
    assert!(titles("zzzz").is_empty() && titles("\" OR *").is_empty() && titles("  ").is_empty());
    let r = e.core.search("kind".into(), 20).unwrap();
    assert_eq!(r.albums[0].title, "Kind of Blue");
    e.core.add_recent_search("Jazz".into()).unwrap();
    e.core.add_recent_search("pop".into()).unwrap();
    e.core.add_recent_search("jazz".into()).unwrap();
    assert_eq!(e.core.recent_searches().unwrap(), ["jazz", "pop"]);
}

#[test]
fn editing_regroups_albums_and_reindexes_search() {
    let e = Env::new("edit");
    let t = e.import("One", "Ana", "Old", "Pop");
    e.import("Two", "Ana", "New", "Pop");
    let edit = MetadataEdit { title: "Uno".into(), artist: "Ana".into(), album: "New".into(), year: Some(2020), ..Default::default() };
    e.core.update_metadata(t.id.clone(), edit).unwrap();
    let albums = e.core.albums().unwrap();
    assert_eq!((albums.len(), albums[0].track_count, albums[0].year), (1, 2, Some(2020)));
    assert_eq!(e.core.search("uno".into(), 5).unwrap().tracks.len(), 1);
    assert_eq!(e.core.search("old".into(), 5).unwrap().tracks.len(), 0);
    assert!(e.core.update_metadata(t.id, MetadataEdit::default()).is_err(), "a title is required");
}

#[test]
fn playlists_and_collections() {
    let e = Env::new("playlists");
    let (a, b) = (e.import("A", "X", "Al", ""), e.import("B", "X", "Al", ""));
    let id = e.core.create_playlist("Mine".into()).unwrap();
    assert_eq!(e.core.add_to_playlist(id.clone(), vec![a.id.clone(), b.id.clone()]).unwrap(), 2);
    assert_eq!(e.core.add_to_playlist(id.clone(), vec![a.id.clone()]).unwrap(), 0, "no repeats");
    e.core.set_playlist_tracks(id.clone(), vec![b.id.clone(), a.id.clone()]).unwrap();
    let order = |c: &Core| c.tracks(LibraryScope::Playlist { id: id.clone() }, TrackSort::Natural).unwrap().into_iter().map(|t| t.title).collect::<String>();
    assert_eq!(order(&e.core), "BA");

    let col = e.core.create_collection("Road trip".into()).unwrap();
    e.core.set_collection_item(col.clone(), CollectionItemKind::Playlist, id.clone(), true).unwrap();
    e.core.set_collection_item(col, CollectionItemKind::Album, a.album_id.clone(), true).unwrap();
    let c = &e.core.collections().unwrap()[0];
    assert_eq!((c.playlists.len(), c.albums.len()), (1, 1));

    e.core.delete_track(a.id).unwrap();
    assert_eq!(order(&e.core), "B");
    assert!(e.core.create_playlist("  ".into()).is_err());
}

#[test]
fn playlist_files_resolve_relative_absolute_and_encoded_paths() {
    let e = Env::new("m3u");
    let (a, b, c) = (e.import("A", "", "", ""), e.import("B", "", "", ""), e.import("C", "", "", ""));
    let f = |p: &str, t: &Track| ImportedFile { original_path: p.into(), track_id: t.id.clone() };
    let files = vec![f("Music/One/song.mp3", &a), f("Music/Two/song.mp3", &b), f("Music/My Song.mp3", &c)];
    let m3u = "\u{feff}#EXTM3U\n#EXTINF:1,x\nTwo/song.mp3\nC:\\Users\\me\\Music\\One\\song.mp3\nfile:///Volumes/x/Music/My%20Song.mp3\nmissing.mp3\n";
    let r = e.core.import_playlist("Road.m3u8".into(), m3u.into(), files.clone()).unwrap();
    assert_eq!((r.matched, r.missing), (3, vec!["missing.mp3".to_string()]));
    let got: String = e.core.tracks(LibraryScope::Playlist { id: r.playlist_id }, TrackSort::Natural).unwrap().into_iter().map(|t| t.title).collect();
    assert_eq!(got, "BAC");
    let r = e.core.import_playlist("x.pls".into(), "[playlist]\nFile1=My Song.mp3\nTitle1=q\n".into(), files).unwrap();
    assert_eq!(r.matched, 1);
}

#[test]
fn queue_and_position_survive_relaunch() {
    let e = Env::new("queue");
    let ts: Vec<Track> = ["A", "B", "C"].iter().map(|t| e.import(t, "X", "", "")).collect();
    let ids: Vec<String> = ts.iter().map(|t| t.id.clone()).collect();
    e.core.queue_set(ids.clone(), Some(1), None).unwrap();
    e.core.queue_append(vec![ids[0].clone()]).unwrap();
    e.core.queue_save_position(42_000).unwrap();
    let again = Env::open(&e.dir);
    let q = again.queue().unwrap();
    assert_eq!((q.entries.len(), q.current_index, q.position_ms), (4, Some(1), 42_000));
    assert_eq!(q.entries[3].track.title, "A");
    assert_eq!(again.queue_peek_next(None, true).unwrap().unwrap().track.title, "C");
    let q = again.delete_track(ts[0].id.clone()).unwrap();
    assert_eq!((q.entries.len(), q.current_index), (2, Some(0)), "both of its places are gone");
}

#[test]
fn recommendations_follow_listening() {
    let e = Env::new("recs");
    let jazz: Vec<Track> = (0..6).map(|i| e.import(&format!("J{i}"), &format!("Jazz {i}"), "", "Jazz")).collect();
    for i in 0..6 {
        e.import(&format!("M{i}"), &format!("Metal {i}"), "", "Metal");
    }
    assert!(!e.core.record_play(jazz[0].id.clone(), 5_000, false).unwrap(), "a skip isn't a play");
    for _ in 0..4 {
        assert!(e.core.record_play(jazz[0].id.clone(), 60_000, true).unwrap());
    }
    assert_eq!(e.core.recently_played(5).unwrap()[0].id, jazz[0].id);
    let recs = e.core.recommendations(5).unwrap();
    assert!(recs.iter().filter(|t| t.genre == "Jazz").count() >= 4, "{recs:?}");
    assert!(recs.iter().all(|t| t.id != jazz[0].id), "just heard");
    let mixes = e.core.daily_mixes().unwrap();
    assert_eq!(mixes[0].title, "Jazz Mix");
    assert_eq!(mixes, e.core.daily_mixes().unwrap(), "stable within a day");
    let mix = e.core.mix_from(jazz[1].id.clone(), 5).unwrap();
    assert!(mix[0].id == jazz[1].id && mix.iter().all(|t| t.genre == "Jazz"));
}

#[test]
fn near_duplicates_are_reported() {
    let e = Env::new("dups");
    for (n, secs) in [("a.wav", 1.0), ("b.wav", 1.5), ("c.wav", 9.0)] {
        let p = e.wav(n, secs, &[("INAM", "Same"), ("IART", "One")]);
        e.core.import_file(p, n.into()).unwrap();
    }
    let g = e.core.duplicates().unwrap();
    assert_eq!((g.len(), g[0].len()), (1, 2));
}

#[test]
fn favorites_follow_the_music() {
    let e = Env::new("favorites");
    let t = e.import("One", "Ana", "Sky", "");
    e.import("Two", "Ana", "Sea", "");
    assert!(e.core.set_liked(t.id.clone(), true).unwrap().liked);
    e.core.set_album_saved(t.album_id.clone(), true).unwrap();
    e.core.set_artist_saved(t.artist_id.clone(), true).unwrap();
    assert_eq!(e.core.favorite_albums(5).unwrap().iter().map(|a| a.title.as_str()).collect::<Vec<_>>(), ["Sky"]);
    assert!(e.core.artists().unwrap()[0].saved);
    let file = e.dir.join("data").join(&t.file_path);
    e.core.delete_track(t.id).unwrap();
    assert!(!file.exists() && e.core.favorite_albums(5).unwrap().is_empty(), "no empty album is left behind");
}
