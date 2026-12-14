//! Types to measure. `-Zprint-type-sizes` only reports types that are
//! actually used, so each one appears in `Measured`.
//!
//! To mirror a Discord struct, copy the field types we believe it has and
//! check that the printed size and offsets match what the binary does.

use std::any::TypeId;
use std::rc::Rc;
use std::sync::Arc;

/// A panic or tracing location as it sits in .rdata: `&str`, line, column.
pub struct LocationMirror {
    pub file: &'static str,
    pub line: u32,
    pub col: u32,
}

/// `Box<dyn Any>` values in `TypeId` registries are this pair.
pub struct RegistryEntry {
    pub id: TypeId,
    pub value: Box<dyn std::any::Any>,
}

pub struct Measured {
    pub str_ref: &'static str,
    pub string: String,
    pub vec: Vec<u8>,
    pub boxed_fn: Box<dyn Fn()>,
    pub opt_boxed_fn: Option<Box<dyn Fn()>>,
    pub rc_str: Rc<str>,
    pub arc_str: Arc<str>,
    pub type_id: TypeId,
    pub opt_u8: Option<u8>,
    pub location: LocationMirror,
    pub registry_entry: RegistryEntry,
}

#[unsafe(no_mangle)]
#[inline(never)]
pub fn measure(m: Measured) -> usize {
    std::hint::black_box(&m);
    std::mem::size_of_val(&m)
}

/// AccessKit 0.25.2, used unmodified by Phoenix. Every frame GPUI builds a
/// TreeUpdate and hands it to the (vendored) Windows adapter.
pub struct AccessKitMeasured {
    pub update: accesskit::TreeUpdate,
    pub node: accesskit::Node,
    pub node_id: accesskit::NodeId,
    pub tree: accesskit::TreeInfo,
    pub role: accesskit::Role,
    pub rect: accesskit::Rect,
}

#[unsafe(no_mangle)]
#[inline(never)]
pub fn measure_accesskit(m: AccessKitMeasured) -> usize {
    std::hint::black_box(&m);
    std::mem::size_of_val(&m)
}

/// How `TreeUpdate.tree == None` is encoded (niche value in the first word).
#[unsafe(no_mangle)]
#[inline(never)]
pub fn accesskit_tree_is_none(u: &accesskit::TreeUpdate) -> bool {
    u.tree.is_none()
}

// SharedString is a SmolStr. Its first byte is the inline length (0..=23) and
// the Static, Heap and Option::None cases live in niches of that byte. Read the
// asm of these to see which values this compiler picked.
pub fn smol_none() -> Option<smol_str::SmolStr> {
    None
}

pub fn smol_static() -> Option<smol_str::SmolStr> {
    Some(smol_str::SmolStr::new_static("static-but-longer-than-23-bytes"))
}

pub fn smol_is_heap(s: &smol_str::SmolStr) -> bool {
    s.is_heap_allocated()
}

pub fn smol_opt_is_none(s: &Option<smol_str::SmolStr>) -> bool {
    s.is_none()
}
