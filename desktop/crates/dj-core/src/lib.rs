//! DJ Assistant core library.
//!
//! This crate is deliberately free of networking dependencies. It reads music
//! files and stores everything it learns in its own SQLite catalogue. The only
//! module that can change a music file is `safe_write` (opt-in, previewed,
//! backed up, verified and reversible).
#![allow(clippy::type_complexity, clippy::too_many_arguments)]
pub mod accounts;
pub mod agent;
pub mod analysis;
pub mod analysis_store;
pub mod api;
pub mod api_next;
pub mod api_tools;
pub mod api_v1;
pub mod assistant;
pub mod autoprep;
pub mod backup;
pub mod crate_manager;
pub mod crate_tree;
pub mod crates;
pub mod db;
pub mod discovery;
pub mod dj_export;
pub mod dupe_review;
pub mod duplicates;
pub mod error;
pub mod export;
pub mod ffmpeg;
pub mod fpmatch;
pub mod gig;
pub mod gigpack;
pub mod health;
pub mod intake;
pub mod jobs;
pub mod journal;
pub mod libmove;
pub mod library;
pub mod media;
pub mod metadata;
pub mod migrate2x;
pub mod online;
pub mod organize;
pub mod paths;
pub mod playlist;
pub mod profile;
pub mod quality;
pub mod relink;
pub mod riddim;
pub mod rules;
pub mod safe_write;
pub mod scanner;
pub mod serato;
pub mod serato_lib;
pub mod sets;
pub mod suggest;
pub mod tag_batch;
pub mod templates;
pub mod text;
pub mod vcopy;
pub mod versions;
pub mod video;
pub mod watcher;
pub mod worker;

pub use api::App;
pub use error::{Error, Result};
