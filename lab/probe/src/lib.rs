//! Rust compiled with Phoenix's exact compiler, for comparing layouts and
//! codegen against the binary. Nothing here is linked or run: no MSVC linker
//! is needed. `lab/layout.sh` prints type layouts with `-Zprint-type-sizes`,
//! and `lab/asm.sh` dumps asm and LLVM IR.
//!
//! - `layouts`: types whose layout the core needs (mirrors of Discord structs,
//!   std types, later GPUI types).
//! - `shapes`: small functions that reproduce a pattern seen in Phoenix, so
//!   the compiled form can be recognized there.

pub mod layouts;
pub mod shapes;
