//! The play queue: ordering, shuffle, repeat and editing. Pure logic, no I/O.

use serde_json::{json, Value};

use crate::{models::Track, util::Rng};

#[derive(Debug, Clone, Copy, PartialEq, Default, uniffi::Enum)]
pub enum RepeatMode {
    #[default]
    Off,
    All,
    One,
}

/// An entry id stays unique when the same track is queued twice.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct QueueEntry {
    pub entry_id: u64,
    pub track: Track,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct QueueSnapshot {
    pub entries: Vec<QueueEntry>,
    pub current_index: Option<u32>,
    pub shuffle: bool,
    pub repeat: RepeatMode,
    pub position_ms: u64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Entry {
    pub id: u64,
    pub track: String,
}

#[derive(Debug, Default, Clone)]
pub struct Queue {
    /// In play order.
    pub entries: Vec<Entry>,
    /// Entry ids in the order they were added, to undo a shuffle.
    original: Vec<u64>,
    pub current: Option<usize>,
    pub shuffle: bool,
    pub repeat: RepeatMode,
    next_id: u64,
}

impl Queue {
    fn make(&mut self, tracks: Vec<String>) -> Vec<Entry> {
        tracks
            .into_iter()
            .map(|track| {
                self.next_id += 1;
                Entry { id: self.next_id, track }
            })
            .collect()
    }

    pub fn current_entry(&self) -> Option<&Entry> {
        self.entries.get(self.current?)
    }

    /// Without `start`, a shuffled queue may begin anywhere.
    pub fn set(&mut self, tracks: Vec<String>, start: Option<usize>, seed: u64) {
        self.entries = self.make(tracks);
        self.original = self.entries.iter().map(|e| e.id).collect();
        if self.entries.is_empty() {
            self.current = None;
            return;
        }
        let mut rng = Rng::new(seed);
        let start = start.unwrap_or(if self.shuffle { rng.below(self.entries.len()) } else { 0 }).min(self.entries.len() - 1);
        self.current = Some(start);
        if self.shuffle {
            self.shuffle_around_current(&mut rng);
        }
    }

    fn shuffle_around_current(&mut self, rng: &mut Rng) {
        if let Some(i) = self.current {
            let cur = self.entries.remove(i);
            rng.shuffle(&mut self.entries);
            self.entries.insert(0, cur);
            self.current = Some(0);
        }
    }

    pub fn set_shuffle(&mut self, on: bool, seed: u64) {
        if on == self.shuffle {
            return;
        }
        self.shuffle = on;
        if on {
            self.shuffle_around_current(&mut Rng::new(seed));
        } else {
            let cur = self.current_entry().map(|e| e.id);
            let rank = |id: u64| self.original.iter().position(|o| *o == id).unwrap_or(usize::MAX);
            let mut e: Vec<(usize, Entry)> = self.entries.iter().map(|e| (rank(e.id), e.clone())).collect();
            e.sort_by_key(|(r, _)| *r);
            self.entries = e.into_iter().map(|(_, e)| e).collect();
            self.current = cur.and_then(|id| self.entries.iter().position(|e| e.id == id));
        }
    }

    /// Queues right after the current track.
    pub fn play_next(&mut self, tracks: Vec<String>) {
        let new = self.make(tracks);
        let ids: Vec<u64> = new.iter().map(|e| e.id).collect();
        let at = self.current.map_or(0, |i| i + 1);
        let orig_at = self
            .current_entry()
            .and_then(|e| self.original.iter().position(|o| *o == e.id))
            .map_or(self.original.len(), |i| i + 1);
        self.entries.splice(at..at, new);
        self.original.splice(orig_at..orig_at, ids);
        self.current = self.current.or((!self.entries.is_empty()).then_some(0));
    }

    pub fn append(&mut self, tracks: Vec<String>) {
        let new = self.make(tracks);
        self.original.extend(new.iter().map(|e| e.id));
        self.entries.extend(new);
        self.current = self.current.or((!self.entries.is_empty()).then_some(0));
    }

    /// Moves an entry so it ends up at `to`. The current track keeps playing.
    pub fn move_entry(&mut self, from: usize, to: usize) {
        if from >= self.entries.len() || from == to {
            return;
        }
        let cur = self.current_entry().map(|e| e.id);
        let e = self.entries.remove(from);
        let to = to.min(self.entries.len());
        self.entries.insert(to, e);
        self.current = cur.and_then(|id| self.entries.iter().position(|e| e.id == id));
        if !self.shuffle {
            self.original = self.entries.iter().map(|e| e.id).collect();
        }
    }

    /// Removes an entry. Returns true if it was the one playing; the entry
    /// after it (or the new last one) then becomes current.
    pub fn remove(&mut self, entry_id: u64) -> bool {
        let Some(i) = self.entries.iter().position(|e| e.id == entry_id) else { return false };
        self.entries.remove(i);
        self.original.retain(|o| *o != entry_id);
        let was_current = self.current == Some(i);
        self.current = match self.current {
            _ if self.entries.is_empty() => None,
            Some(c) if i < c => Some(c - 1),
            Some(c) => Some(c.min(self.entries.len() - 1)),
            None => None,
        };
        was_current
    }

    /// Drops everything after the current track.
    pub fn clear_upcoming(&mut self) {
        self.entries.truncate(self.current.map_or(0, |i| i + 1));
        let keep: Vec<u64> = self.entries.iter().map(|e| e.id).collect();
        self.original.retain(|o| keep.contains(o));
    }

    /// The index that follows. `auto` is the track ending by itself, which is
    /// the only time "repeat one" applies; a tap on Next always moves on.
    pub fn next_index(&self, from: Option<usize>, auto: bool) -> Option<usize> {
        let i = from?;
        match self.repeat {
            RepeatMode::One if auto => Some(i),
            _ if i + 1 < self.entries.len() => Some(i + 1),
            RepeatMode::All | RepeatMode::One => Some(0),
            RepeatMode::Off => None,
        }
    }

    pub fn previous_index(&self) -> Option<usize> {
        match self.current? {
            0 if self.repeat == RepeatMode::All => Some(self.entries.len() - 1),
            0 => Some(0),
            i => Some(i - 1),
        }
    }

    pub fn to_json(&self) -> String {
        json!({
            "e": self.entries.iter().map(|e| json!([e.id, e.track])).collect::<Vec<_>>(),
            "o": self.original, "c": self.current, "s": self.shuffle, "n": self.next_id,
            "r": match self.repeat { RepeatMode::Off => 0, RepeatMode::All => 1, RepeatMode::One => 2 },
        })
        .to_string()
    }

    pub fn from_json(s: &str) -> Option<Self> {
        let v: Value = serde_json::from_str(s).ok()?;
        let entries: Vec<Entry> = v["e"]
            .as_array()?
            .iter()
            .filter_map(|e| Some(Entry { id: e[0].as_u64()?, track: e[1].as_str()?.to_string() }))
            .collect();
        Some(Queue {
            original: v["o"].as_array()?.iter().filter_map(Value::as_u64).collect(),
            current: v["c"].as_u64().map(|c| c as usize).filter(|c| *c < entries.len()),
            shuffle: v["s"].as_bool()?,
            repeat: match v["r"].as_u64()? {
                1 => RepeatMode::All,
                2 => RepeatMode::One,
                _ => RepeatMode::Off,
            },
            next_id: v["n"].as_u64()?,
            entries,
        })
    }

    /// Drops entries whose track no longer exists.
    pub fn retain(&mut self, keep: impl Fn(&str) -> bool) {
        let gone: Vec<u64> = self.entries.iter().filter(|e| !keep(&e.track)).map(|e| e.id).collect();
        for id in gone {
            self.remove(id);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn queue(n: usize) -> Queue {
        let mut q = Queue::default();
        q.set((0..n).map(|i| i.to_string()).collect(), Some(0), 1);
        q
    }
    fn order(q: &Queue) -> String {
        q.entries.iter().map(|e| e.track.as_str()).collect::<Vec<_>>().join(",")
    }

    #[test]
    fn repeat_modes() {
        let mut q = queue(2);
        assert_eq!(q.next_index(q.current, true), Some(1));
        q.current = Some(1);
        assert_eq!(q.next_index(q.current, true), None);
        q.repeat = RepeatMode::All;
        assert_eq!(q.next_index(q.current, true), Some(0));
        q.repeat = RepeatMode::One;
        assert_eq!(q.next_index(q.current, true), Some(1), "repeats when the track ends");
        assert_eq!(q.next_index(q.current, false), Some(0), "but Next still moves on");
    }

    #[test]
    fn shuffle_keeps_current_and_restores_order() {
        let mut q = queue(30);
        q.current = Some(7);
        q.set_shuffle(true, 42);
        assert_eq!(q.current_entry().unwrap().track, "7");
        assert_eq!(q.current, Some(0), "everything else is still to come");
        let shuffled = order(&q);
        assert_ne!(shuffled, order(&queue(30)));
        q.set_shuffle(false, 0);
        assert_eq!(order(&q), order(&queue(30)));
        assert_eq!(q.current, Some(7));
    }

    #[test]
    fn play_next_survives_unshuffle() {
        let mut q = queue(5);
        q.current = Some(2);
        q.set_shuffle(true, 9);
        q.play_next(vec!["x".into(), "y".into()]);
        assert_eq!(q.entries[1].track, "x");
        q.set_shuffle(false, 0);
        assert_eq!(order(&q), "0,1,2,x,y,3,4");
    }

    #[test]
    fn move_and_remove_follow_current() {
        let mut q = queue(5);
        q.current = Some(2);
        q.move_entry(0, 4);
        assert_eq!(order(&q), "1,2,3,4,0");
        assert_eq!(q.current_entry().unwrap().track, "2");
        assert!(!q.remove(q.entries[0].id));
        assert_eq!(q.current_entry().unwrap().track, "2");
        assert!(q.remove(q.entries[0].id));
        assert_eq!(q.current_entry().unwrap().track, "3");
        q.clear_upcoming();
        assert_eq!(order(&q), "3");
        assert!(q.remove(q.entries[0].id));
        assert_eq!(q.current, None);
    }

    #[test]
    fn same_track_twice_has_distinct_entries() {
        let mut q = queue(1);
        q.append(vec!["0".into()]);
        assert_ne!(q.entries[0].id, q.entries[1].id);
    }

    #[test]
    fn json_round_trip() {
        let mut q = queue(6);
        q.set_shuffle(true, 3);
        q.repeat = RepeatMode::One;
        let mut r = Queue::from_json(&q.to_json()).unwrap();
        assert_eq!(order(&r), order(&q));
        r.set_shuffle(false, 0);
        assert_eq!(order(&r), "0,1,2,3,4,5");
        assert_eq!(r.repeat, RepeatMode::One);
        assert!(Queue::from_json("junk").is_none());
    }
}
