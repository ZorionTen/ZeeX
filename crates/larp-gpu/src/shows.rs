//! Diagnostics: what each host descriptor shows, and the descriptors that
//! show a host object the host has destroyed.
//!
//! A descriptor holds no reference: a slot that shows a texture stays as
//! it was written when the texture is destroyed, and a program that reads
//! it then reads memory the card has unmapped, a page fault of the card.
//! The layer keeps a slot's texture alive by a reference beside the slot
//! (`crate::descriptor::host`, `HostHeap::kept`; a list's and a staged
//! view's own). This record does not rest on those references: every
//! write of a view descriptor tells it the object written ([`wrote`]), and
//! the host tells it each such object's end (`crate::host::watch_shown`).
//! A descriptor that shows the object then is one the references missed:
//! it is said with the place that wrote it ([`gone`]), counted until it is
//! written again, and said again when a stage's list of slots names it
//! ([`listed`]): that stage's program reads the destroyed object.
//!
//! The record runs in a build with the `diagnostics` feature, and otherwise
//! only when `LARP_SHOWS` says so ([`on`]): off, every entry returns at once,
//! the descriptor-write path costing a load and a return, and nothing of the
//! record is made.

use std::sync::OnceLock;

use windows::Win32::Graphics::Direct3D12::{D3D12_CPU_DESCRIPTOR_HANDLE, ID3D12Resource};

pub(crate) use on::{WHAT, gone, heap, line, listed, stale_any};

/// Whether the record runs: always in a build with the `diagnostics`
/// feature, and otherwise what `LARP_SHOWS` says ([`word`]), read once per
/// run. Off, each entry of this module returns immediately: no allocation,
/// no record, no line.
#[inline]
pub(crate) fn on() -> bool {
    if cfg!(feature = "diagnostics") {
        return true;
    }
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| word(std::env::var_os("LARP_SHOWS").as_deref()))
}

/// Whether a value of `LARP_SHOWS` turns the record on: `1`, `on`, `true` or
/// `yes`, in any case, with the space cmd keeps about it trimmed (`set
/// LARP_SHOWS=1 && ...` stores `"1 "`). No value, and any other value, is
/// off.
fn word(value: Option<&std::ffi::OsStr>) -> bool {
    value.is_some_and(|v| {
        matches!(
            v.to_string_lossy().trim().to_ascii_lowercase().as_str(),
            "1" | "on" | "true" | "yes"
        )
    })
}

#[cfg(all(test, feature = "diagnostics"))]
pub(crate) use on::shown_object;

/// The descriptor at `at` was written by `by`: a view of `object`, or one
/// of no host object (a null view, a constant view, a structure's).
#[inline]
pub(crate) fn wrote(at: D3D12_CPU_DESCRIPTOR_HANDLE, object: Option<&ID3D12Resource>, by: &'static str) {
    if !on() {
        return;
    }
    on::wrote(at.ptr, object, by);
}

mod on {
    use std::sync::Mutex;
    use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering::Relaxed};

    use windows::Win32::Graphics::Direct3D12::ID3D12Resource;
    use windows::core::Interface;

    use crate::host::FastMap;

    /// What `crate::host`'s note of an object's end carries for this record.
    pub(crate) const WHAT: &str = "an object a descriptor showed";

    /// A descriptor's last write of an object.
    #[derive(Clone, Copy)]
    struct Shown {
        object: usize,
        by: &'static str,
        frame: u64,
    }

    /// A descriptor that shows a destroyed object.
    struct Stale {
        shape: std::sync::Arc<str>,
        by: &'static str,
        /// The frames of the write and of the object's end.
        frames: [u64; 2],
        /// Whether a list that names it was said.
        said: bool,
    }

    /// A host view heap's slots, for a descriptor's place: its first
    /// handle, the handles' step, and where its title slots, its lists'
    /// single slots and its staged views end.
    #[derive(Clone, Copy)]
    struct Heap {
        cpu: usize,
        step: usize,
        ends: [u32; 3],
    }

    #[derive(Default)]
    struct Record {
        /// By descriptor handle.
        shown: FastMap<usize, Shown>,
        /// By object, from its first write into a descriptor to its end:
        /// the descriptors that show it now.
        objects: FastMap<usize, u32>,
        stale: FastMap<usize, Stale>,
        heaps: Vec<Heap>,
    }

    static RECORD: Mutex<Option<Record>> = Mutex::new(None);
    /// The stale descriptors now ([`Record::stale`]'s length).
    static STALE: AtomicUsize = AtomicUsize::new(0);
    /// Since the start: objects destroyed while a descriptor showed them,
    /// those descriptors, the ones written again since, and binds whose
    /// list named one.
    static N: [AtomicU64; 4] = [const { AtomicU64::new(0) }; 4];
    const N_OBJECTS: usize = 0;
    const N_SLOTS: usize = 1;
    const N_REWRITTEN: usize = 2;
    const N_LISTED: usize = 3;
    /// The lines said of each kind.
    const SAID_MOST: u64 = 600;

    fn record() -> std::sync::MutexGuard<'static, Option<Record>> {
        RECORD.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// A host view heap was made: its first handle, the handles' step, and
    /// the ends of its title slots, single slots and staged views.
    /// The heap starts null: what the record has of handles in its range
    /// (a heap made before in the same memory) is dropped.
    pub(crate) fn heap(cpu: usize, step: u32, ends: [u32; 3]) {
        if !super::on() {
            return;
        }
        let mut guard = record();
        let r = guard.get_or_insert_with(Default::default);
        let range = cpu..cpu + step as usize * ends[2] as usize;
        let Record { shown, objects, stale, heaps } = r;
        shown.retain(|at, s| {
            let out = !range.contains(at);
            if !out && let Some(n) = objects.get_mut(&s.object) {
                *n = n.saturating_sub(1);
            }
            out
        });
        stale.retain(|at, _| !range.contains(at));
        STALE.store(stale.len(), Relaxed);
        heaps.retain(|h| !range.contains(&h.cpu));
        heaps.push(Heap { cpu, step: step as usize, ends });
    }

    /// Where the descriptor at `at` is.
    fn place(heaps: &[Heap], at: usize) -> String {
        for h in heaps {
            let Some(index) = at.checked_sub(h.cpu).map(|d| d / h.step.max(1)) else {
                continue;
            };
            if index as u64 >= u64::from(h.ends[2]) {
                continue;
            }
            let index = index as u32;
            let region = match index {
                i if i < h.ends[0] => "a title slot",
                i if i < h.ends[1] => "a single slot of a list's",
                _ => "a staged view's slot",
            };
            return format!("slot {index} ({region})");
        }
        format!("a descriptor of another heap at {at:#x}")
    }

    #[cfg(test)]
    pub(crate) fn shown_object(at: usize) -> Option<usize> {
        record().as_ref()?.shown.get(&at).map(|s| s.object)
    }

    /// [`super::wrote`]'s work, which has said the record is on.
    pub(super) fn wrote(at: usize, object: Option<&ID3D12Resource>, by: &'static str) {
        let frame = crate::frame::current();
        let raw = object.map_or(0, |o| o.as_raw() as usize);
        let first = {
            let mut guard = record();
            let r = guard.get_or_insert_with(Default::default);
            if r.stale.remove(&at).is_some() {
                STALE.store(r.stale.len(), Relaxed);
                N[N_REWRITTEN].fetch_add(1, Relaxed);
            }
            let old = if raw == 0 { r.shown.remove(&at) } else { r.shown.insert(at, Shown { object: raw, by, frame }) };
            if old.is_some_and(|o| o.object == raw) {
                return;
            }
            if let Some(n) = old.and_then(|o| r.objects.get_mut(&o.object)) {
                *n = n.saturating_sub(1);
            }
            if raw == 0 {
                return;
            }
            match r.objects.get_mut(&raw) {
                Some(n) => {
                    *n += 1;
                    false
                }
                None => {
                    r.objects.insert(raw, 1);
                    true
                }
            }
        };
        // The object's first descriptor: its end is told from here on. (The
        // caller holds the object, so it does not end before this.)
        if first && let Some(object) = object {
            // SAFETY: a plain query of a live object.
            let d = unsafe { object.GetDesc() };
            crate::host::watch_shown(
                object,
                format!(
                    "{}x{}x{} levels={} format={} flags={:#x} dimension={}, object {raw:#x}",
                    d.Width, d.Height, d.DepthOrArraySize, d.MipLevels, d.Format.0, d.Flags.0, d.Dimension.0
                ),
            );
        }
    }

    /// The host destroyed `object` (`shape`: what it was). Called from the
    /// host's destruction of the object, on whatever thread let go of its
    /// last reference: nothing of the layer's is locked here but the record.
    pub(crate) fn gone(object: usize, shape: &str) {
        if !super::on() {
            return;
        }
        let frame = crate::frame::current();
        let mut said = Vec::new();
        {
            let mut guard = record();
            let Some(r) = guard.as_mut() else { return };
            if r.objects.remove(&object).is_none_or(|n| n == 0) {
                return;
            }
            let at: Vec<(usize, Shown)> = r.shown.iter().filter(|(_, s)| s.object == object).map(|(&at, &s)| (at, s)).collect();
            if at.is_empty() {
                return;
            }
            N[N_OBJECTS].fetch_add(1, Relaxed);
            N[N_SLOTS].fetch_add(at.len() as u64, Relaxed);
            let shape: std::sync::Arc<str> = shape.into();
            for (at, s) in at {
                r.shown.remove(&at);
                said.push(format!("{}, written {} in frame {}", place(&r.heaps, at), s.by, s.frame));
                r.stale.insert(at, Stale { shape: shape.clone(), by: s.by, frames: [s.frame, frame], said: false });
            }
            STALE.store(r.stale.len(), Relaxed);
        }
        static SAID: AtomicU64 = AtomicU64::new(0);
        if SAID.fetch_add(1, Relaxed) < SAID_MOST {
            let n = said.len();
            said.truncate(12);
            tracing::error!(
                "descriptors of destroyed objects: the host destroyed {shape} in frame {frame} while {n} descriptor(s) showed \
                 it: {}",
                said.join("; ")
            );
        }
    }

    /// Whether any descriptor shows a destroyed object now.
    pub(crate) fn stale_any() -> bool {
        if !super::on() {
            return false;
        }
        STALE.load(Relaxed) != 0
    }

    /// A bind of `program` reads the list of slots `words` (a word with its
    /// top bit set is no slot); `cpu` gives a slot's handle. Said for each
    /// stale descriptor a list names, once.
    pub(crate) fn listed(words: &[u32], cpu: impl Fn(u32) -> usize, program: impl FnOnce() -> String) {
        if !stale_any() {
            return;
        }
        let frame = crate::frame::current();
        let mut said = Vec::new();
        let mut named = 0;
        {
            let mut guard = record();
            let Some(r) = guard.as_mut() else { return };
            for (k, &word) in words.iter().enumerate() {
                if word & (1 << 31) != 0 {
                    continue;
                }
                let at = cpu(word);
                let Some(s) = r.stale.get_mut(&at) else { continue };
                named += 1;
                if !s.said {
                    s.said = true;
                    said.push(format!(
                        "entry {k}: {} shows {}, written {} in frame {}, destroyed in frame {}",
                        place(&r.heaps, at),
                        s.shape,
                        s.by,
                        s.frames[0],
                        s.frames[1]
                    ));
                }
            }
        }
        if named == 0 {
            return;
        }
        N[N_LISTED].fetch_add(1, Relaxed);
        static SAID: AtomicU64 = AtomicU64::new(0);
        if !said.is_empty() && SAID.fetch_add(1, Relaxed) < SAID_MOST {
            tracing::error!(
                "descriptors of destroyed objects: in frame {frame} a bind of program {} reads a list of slots that names \
                 {named} of them (each said at its first bind): {}",
                program(),
                said.join("; ")
            );
        }
    }

    /// The report's line: the counts since the start and the stale
    /// descriptors now, by where they are and what wrote them.
    pub(crate) fn line() {
        if !super::on() {
            return;
        }
        let n: [u64; 4] = std::array::from_fn(|i| N[i].load(Relaxed));
        if n[N_OBJECTS] == 0 {
            return;
        }
        let (now, kinds) = {
            let guard = record();
            let Some(r) = guard.as_ref() else { return };
            let mut kinds: std::collections::BTreeMap<(String, &'static str), u32> = std::collections::BTreeMap::new();
            for (&at, s) in &r.stale {
                let place = place(&r.heaps, at);
                let region = place.split_once('(').map_or(place.as_str(), |p| p.1.trim_end_matches(')')).to_owned();
                *kinds.entry((region, s.by)).or_default() += 1;
            }
            (r.stale.len(), kinds)
        };
        let kinds: Vec<String> = kinds.into_iter().map(|((region, by), n)| format!("{n} {region} written {by}")).collect();
        tracing::debug!(
            "  descriptors of destroyed objects (must be 0): since the start {} objects destroyed while {} descriptors showed \
             them, {} of those written again since, {} binds whose list of slots named one; now {now}: {}",
            n[N_OBJECTS],
            n[N_SLOTS],
            n[N_REWRITTEN],
            n[N_LISTED],
            if kinds.is_empty() { "none".to_owned() } else { kinds.join(", ") }
        );
    }
}

#[cfg(test)]
mod tests {
    use std::ffi::OsStr;

    use super::word;

    fn on_for(value: &str) -> bool {
        word(Some(OsStr::new(value)))
    }

    #[test]
    fn larp_shows_is_off_unset_and_on_for_the_four_words() {
        assert!(!word(None), "unset");
        for value in ["1", "on", "yes", "true", "ON", "Yes", "TRUE", " 1 ", "1\r", "  on"] {
            assert!(on_for(value), "{value:?} should be on");
        }
    }

    #[test]
    fn larp_shows_is_off_for_every_other_value() {
        for value in ["", " ", "2", "00", "0", "off", "false", "no", "offline", "shows", "\"1\""] {
            assert!(!on_for(value), "{value:?} should be off");
        }
    }

    #[test]
    fn a_diagnostics_build_has_the_record_on_without_the_switch() {
        if cfg!(feature = "diagnostics") {
            assert!(super::on());
        }
    }
}
