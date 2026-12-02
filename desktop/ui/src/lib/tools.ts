// API calls and types for the 3.0 library tools. Every one of these changes
// the DJ Assistant catalogue only; music files and Serato's folder are read.
import { call } from "./api";
import type { TrackRow, TracklistMatch } from "./types";

export interface RelinkCandidate {
  id: number; path: string; score: number; confidence: "high" | "medium" | "low";
  reasons: string[]; older_copy: boolean; audio_similarity: number | null;
}
export interface MissingTrack {
  id: number; artist: string | null; title: string | null; old_path: string; last_seen_at: number;
  crates: number; has_edits: boolean; plays: number; candidates: RelinkCandidate[];
}
export interface RelinkEntry { id: number; track_id: number; old_path: string; new_path: string; evidence: string | null; at: number; undone_at: number | null }

export interface CopyFacts {
  track: TrackRow; sample_rate: number | null; crates: string[]; cue_points: number | null; loops: number | null;
  plays: number; has_edits: boolean; analysed: boolean; audio_vs_first: number | null; score: number; reasons: string[];
}
export interface DupReview { copies: CopyFacts[]; suggested_keep: number | null; summary: string }

export interface VersionSlot { family: string; detail: string | null; clean_explicit: string | null; tracks: TrackRow[] }
export interface Work { key: string; artist: string; title: string; versions: VersionSlot[]; has_copies: boolean }

export interface CrateNode {
  id: number; name: string; kind: string; parent_id: number | null; path: string;
  tracks: number; missing: number; children: number; issues: ("empty" | "all_missing" | "some_missing" | "same_name")[];
}
export interface SeratoCrate {
  file: string; path: string; depth: number; tracks: number; missing: number; in_library: number;
  empty: boolean; not_in_order: boolean; modified: number | null;
}
export interface SeratoTree {
  crates: SeratoCrate[]; smart_crates: number; empty: number; not_in_order: number; with_missing: number; order_file: boolean; note: string;
}

export type PlaylistMatch = TracklistMatch & { format: "text" | "csv" | "m3u" | "spotify"; playlist_name?: string };

export interface RiddimMember { track: TrackRow; evidence: string; confirmed: boolean }
export interface RiddimGroup { key: string; name: string; members: RiddimMember[]; possible: { track: TrackRow; evidence: string }[] }

export const tools = {
  relinkCandidates: () => call<MissingTrack[]>("relink_candidates", { limit: 2000 }),
  relinkApply: (pairs: { old_id: number; new_id: number }[]) =>
    call<{ relinked: { track_id: number; old_path: string; new_path: string }[]; skipped: { old_id: number; reason: string }[]; note: string }>("relink_apply", { pairs, approved: true }),
  relinkHistory: () => call<RelinkEntry[]>("relink_history", { limit: 200 }),
  relinkUndo: (id: number) => call("relink_undo", { id }),
  dupReview: (ids: number[]) => call<DupReview>("dup_review", { ids }),
  versions: (text?: string) => call<Work[]>("versions", { text: text || null, limit: 500 }),
  crateTree: () => call<CrateNode[]>("crate_tree"),
  crateDeleteEmpty: (ids: number[]) => call<{ deleted: number[]; skipped: number[] }>("crate_delete_empty", { ids }),
  crateMerge: (target: number, sources: number[]) => call<{ tracks_added: number }>("crate_merge", { target, sources }),
  seratoCrateTree: (path: string) => call<SeratoTree>("serato_crate_tree", { path }),
  playlistMatch: (text: string) => call<PlaylistMatch>("playlist_match", { text }),
  playlistSpotify: (link: string) => call<PlaylistMatch>("playlist_spotify", { link }),
  playlistCreateCrate: (name: string, ids: number[]) => call<{ crate_id: number; added: number }>("playlist_create_crate", { name, ids, parent_id: null }),
  riddims: () => call<RiddimGroup[]>("riddims", { possible: true }),
  riddimReview: (ids: number[], name: string, decision: "confirmed" | "rejected") => call("riddim_review", { ids, name, decision }),
};
