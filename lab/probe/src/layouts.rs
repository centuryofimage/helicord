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
