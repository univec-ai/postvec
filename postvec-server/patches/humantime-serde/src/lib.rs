//! Compatibility for nodecraft's serde attributes.
pub use awhile::serde::*;

/// Support the crate's public re-export for consumers using its duration API.
pub mod re {
    pub use awhile as humantime;
}
