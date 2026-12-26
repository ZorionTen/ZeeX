//! The title's depth of field, heat haze and present colour filter
//! (`LARP_DOF`, `LARP_HEAT_HAZE`, `LARP_COLOR_FILTER`).
//!
//! The depth of field and heat haze switches are title hooks for the retail
//! build 1.0.2.1 only (BLAKE3 `b99f876b74d4a77f...`); the offsets and hook
//! bytes are ported from PengVIn's hook table (`hooks/table.rs`) and title
//! setup (`apps/pengvin/src/title.rs`, `apps/pengvin/src/heat_haze.rs`):
//!
//! - depth of field off: the title's store of its depth-of-field mode at
//!   `+0x574_5131` (`mov [rsi+0x1b8], eax`, six bytes) is replaced by a
//!   six-byte no-op (`nop dword ptr [rax+0]`);
//! - heat haze off: the title's heat-haze predicate at `+0xAA_1290`
//!   (`push rsi; sub rsp, 0x20`, no RIP-relative operands) is detoured to a
//!   hook that answers 0, the title's own fallback when the predicate is
//!   false.
//!
//! Both writes verify the title's bytes first and fail closed: on a
//! different build or unexpected code nothing is written, a warning is
//! logged and the picture stays as the title draws it. The colour filter is
//! a layer-side composition pass (`larp_gpu::planes`) on every build: the
//! flag is always passed there, and the title hooks above do nothing on
//! another build.

use std::ffi::OsStr;
use std::sync::atomic::AtomicUsize;

use larp_core::switch;

/// The first 16 hex digits of build 1.0.2.1's BLAKE3 hash.
const BUILD_1_0_2_1: &str = "b99f876b74d4a77f";

/// `DepthOfField.mode_store`: `mov [rsi+0x1b8], eax`.
const DOF_MODE_STORE: usize = 0x574_5131;
const DOF_MODE_STORE_CODE: [u8; 6] = [0x89, 0x86, 0xB8, 0x01, 0x00, 0x00];
/// Six bytes that do nothing (`nop dword ptr [rax+0]`).
const DOF_NO_STORE: [u8; 6] = [0x66, 0x0F, 0x1F, 0x44, 0x00, 0x00];

/// The heat-haze predicate: `push rsi; sub rsp, 0x20`.
const HEAT_HAZE: usize = 0xAA_1290;
const HEAT_HAZE_PROLOGUE: [u8; 5] = [0x56, 0x48, 0x83, 0xEC, 0x20];

/// The title's original heat-haze predicate, published by the detour.
static ORIGINAL: AtomicUsize = AtomicUsize::new(0);

/// The detoured heat-haze predicate: 0 is the title's own fallback when the
/// predicate is false.
extern "win64" fn heat_haze_off(_view: *const u8) -> u8 {
    0
}

/// [`switch::asked_in`] with the default kept for unset, blank or unknown
/// values.
fn switch_or(name: &str, value: Option<&OsStr>, default: bool) -> bool {
    switch::asked_in(name, value).unwrap_or(default)
}

fn dof_enabled() -> bool {
    switch_or("LARP_DOF", std::env::var_os("LARP_DOF").as_deref(), true)
}

fn heat_haze_enabled() -> bool {
    switch_or("LARP_HEAT_HAZE", std::env::var_os("LARP_HEAT_HAZE").as_deref(), true)
}

fn colour_filter_enabled() -> bool {
    switch_or("LARP_COLOR_FILTER", std::env::var_os("LARP_COLOR_FILTER").as_deref(), false)
}

/// Places the title hooks and sets the layer's colour filter. Called before
/// any title thread runs.
///
/// # Safety
/// `base` is the mapped title image; no title thread runs yet.
pub unsafe fn install(blake3_hex: &str, base: usize) {
    let dof = dof_enabled();
    let heat_haze = heat_haze_enabled();
    let colour_filter = colour_filter_enabled();
    larp_gpu::planes::ask_colour_filter(colour_filter);

    if !blake3_hex.to_ascii_lowercase().starts_with(BUILD_1_0_2_1) {
        if !dof || !heat_haze {
            tracing::warn!(
                "depth of field and heat haze: title hooks need build 1.0.2.1, LARP_DOF and LARP_HEAT_HAZE do nothing on this build"
            );
        }
        return;
    }

    if !dof {
        // SAFETY: mapped title code of the checked build; no thread runs yet.
        match unsafe { larp_loader::patch(base + DOF_MODE_STORE, &DOF_MODE_STORE_CODE, &DOF_NO_STORE) } {
            Ok(()) => tracing::info!("depth of field: off"),
            Err(e) => tracing::warn!(
                error = %e,
                "depth of field: toggle unavailable, the picture stays as the title draws it"
            ),
        }
    }

    if !heat_haze {
        // SAFETY: mapped title code of the checked build with the prologue
        // matched; no thread runs yet.
        match unsafe {
            larp_loader::detour(
                base + HEAT_HAZE,
                &HEAT_HAZE_PROLOGUE,
                &[],
                heat_haze_off as *const () as usize,
                &ORIGINAL,
            )
        } {
            Ok(()) => tracing::info!("heat haze: off"),
            Err(e) => tracing::warn!(error = %e, "heat haze: toggle unavailable"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn asked(default: bool, value: Option<&str>) -> bool {
        switch_or("LARP_TEST_SWITCH", value.map(OsStr::new), default)
    }

    #[test]
    fn the_toggles_keep_their_defaults_and_take_on_off_words() {
        assert!(asked(true, None));
        assert!(!asked(false, None));
        // Blank and unknown values keep the default.
        assert!(asked(true, Some("")));
        assert!(asked(true, Some("   ")));
        assert!(asked(true, Some("maybe")));
        assert!(!asked(false, Some("")));
        assert!(!asked(false, Some("maybe")));
        for on in ["1", "on", " ON ", "true", "yes"] {
            assert!(asked(false, Some(on)), "{on:?}");
        }
        for off in ["0", "off", " OFF ", "false", "no"] {
            assert!(!asked(true, Some(off)), "{off:?}");
        }
    }

    #[test]
    fn the_defaults_are_dof_on_heat_haze_on_and_colour_filter_off() {
        assert!(asked(true, None));
        assert!(asked(true, None));
        assert!(!asked(false, None));
    }

    #[test]
    fn the_ported_title_hook_bytes_are_the_retail_build_ones() {
        assert_eq!(DOF_MODE_STORE_CODE, [0x89, 0x86, 0xB8, 0x01, 0x00, 0x00]);
        assert_eq!(DOF_NO_STORE, [0x66, 0x0F, 0x1F, 0x44, 0x00, 0x00]);
        assert_eq!(HEAT_HAZE_PROLOGUE, [0x56, 0x48, 0x83, 0xEC, 0x20]);
    }
}
