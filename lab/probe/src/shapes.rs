//! Codegen samples. Each function reproduces a pattern seen in Phoenix and is
//! `#[unsafe(no_mangle)]` + `#[inline(never)]` so it can be found by name in
//! `lab/out/probe.s`.

use std::any::{Any, TypeId};
use std::collections::HashMap;
use std::hint::black_box;

/// A `TypeId -> Box<dyn Any>` registry lookup, like `user_settings_pages_hooks`:
/// Phoenix loads the 16-byte TypeId with movdqu and checks the downcast with pcmpeqb.
#[unsafe(no_mangle)]
#[inline(never)]
pub fn registry_get(map: &HashMap<TypeId, Box<dyn Any>>) -> Option<&fn() -> u32> {
    map.get(&TypeId::of::<u32>())?.downcast_ref::<fn() -> u32>()
}

/// A `match` on a fieldless enum read from a struct, like the settings
/// section host's `match state.page`.
#[repr(u8)]
#[derive(Clone, Copy)]
pub enum Page {
    A,
    B,
    C,
    D,
    E,
}

#[unsafe(no_mangle)]
#[inline(never)]
pub fn dispatch(page: Page) -> u32 {
    match page {
        Page::A => black_box(10),
        Page::B => black_box(21),
        Page::C => black_box(32),
        Page::D => black_box(43),
        Page::E => black_box(54),
    }
}

/// The reverse direction, page to key, as Phoenix's page-to-panel-key table.
#[unsafe(no_mangle)]
#[inline(never)]
pub fn page_key(page: Page) -> &'static str {
    match page {
        Page::A => "alpha_panel",
        Page::B => "beta_panel",
        Page::C => "gamma_panel",
        Page::D => "delta_panel_longer",
        Page::E => "epsilon",
    }
}

/// A string match, like panel key to page.
#[unsafe(no_mangle)]
#[inline(never)]
pub fn key_to_page(key: &str) -> Option<Page> {
    Some(match key {
        "alpha_panel" => Page::A,
        "beta_panel" => Page::B,
        "gamma_panel" => Page::C,
        "delta_panel_longer" => Page::D,
        "epsilon" => Page::E,
        _ => return None,
    })
}

// GPUI text decorations, for how `None` is stored in TextRun (core/ui/text.zig).
#[derive(Clone, Copy)]
#[repr(C)]
pub struct Hsla {
    pub h: f32,
    pub s: f32,
    pub l: f32,
    pub a: f32,
}
#[derive(Clone, Copy)]
pub struct Pixels(pub f32);
pub struct UnderlineStyle {
    pub thickness: Pixels,
    pub color: Option<Hsla>,
    pub wavy: bool,
}
pub struct StrikethroughStyle {
    pub thickness: Pixels,
    pub color: Option<Hsla>,
}

#[unsafe(no_mangle)]
pub fn probe_no_underline(out: &mut Option<UnderlineStyle>) {
    *out = None;
}
#[unsafe(no_mangle)]
pub fn probe_no_strikethrough(out: &mut Option<StrikethroughStyle>) {
    *out = None;
}
#[unsafe(no_mangle)]
pub fn probe_no_background(out: &mut Option<Hsla>) {
    *out = None;
}
