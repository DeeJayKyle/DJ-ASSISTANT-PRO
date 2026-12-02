// API calls and types for the 3.0 library tools. Every one of these changes
// the DJ Assistant catalogue only; music files and Serato's folder are read.
import { call, type Selection } from "./api";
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

// ---- tools that copy or restore files ----
export interface BackupPart { name: string; kind: "catalogue" | "serato" | "music"; source: string; files: number; bytes: number }
export interface BackupRequest { dest: string; catalogue: boolean; serato_dirs: string[]; root_ids: number[]; label?: string | null }
export interface BackupPlan { folder: string; parts: BackupPart[]; total_bytes: number; free_bytes: number | null; enough_space: boolean; warnings: string[] }
export interface BackupRow {
  id: number; path: string; exists: boolean; label: string | null; created_at: number; parts: BackupPart[]; files: number; bytes: number; complete: boolean;
  verified_at: number | null; verify_ok: boolean | null; test_restored_at: number | null; test_restore_ok: boolean | null;
}
export interface RestorePreview {
  catalogue: { tracks: number; crates: number; created_at: number } | null; changed: number; missing: number; same: number;
  items: { part: string; target: string; status: "changed" | "missing"; size: number }[]; note: string;
}
export interface MovePlan { root_id: number; from: string; to: string; files: number; bytes: number; tracks: number; free_bytes: number | null; enough_space: boolean }
export interface MoveRow { id: number; root_id: number; old_path: string; new_path: string; files: number; bytes: number; copied_at: number | null; switched_at: number | null; switched_back_at: number | null }
export interface IntakeItem { from: string; to: string; artist: string | null; title: string | null; genre: string | null; bpm: number | null; size: number; status: "ready" | "owned" | "blocked"; note: string | null; owned_track_id: number | null }
export interface IntakeArgs { source: string; root_id: number; template: string; crate_name: string | null }

export const fileTools = {
  backupPlan: (request: BackupRequest) => call<BackupPlan>("backup_plan", { request }),
  backupStart: (request: BackupRequest) => call("backup_start", { request, approved: true }),
  backupList: () => call<BackupRow[]>("backup_list"),
  backupVerify: (path: string) => call("backup_verify", { path }),
  backupTest: (path: string) => call("backup_test", { path }),
  restorePreview: (path: string, parts: string[]) => call<RestorePreview>("restore_preview", { path, parts }),
  restoreStart: (path: string, parts: string[]) => call("restore_start", { path, parts, approved: true }),
  movePlan: (root_id: number, dest: string) => call<MovePlan>("library_move_plan", { root_id, dest }),
  moveCopy: (root_id: number, dest: string) => call("library_move_copy", { root_id, dest, approved: true }),
  moveSwitch: (id: number) => call<{ tracks: number; note: string }>("library_move_switch", { id, approved: true }),
  moveBack: (id: number) => call<{ tracks: number }>("library_move_back", { id }),
  moves: () => call<MoveRow[]>("library_moves"),
  intakePlan: (a: IntakeArgs) => call<{ items: IntakeItem[]; root_path: string }>("intake_plan", { ...a }),
  intakeStart: (a: IntakeArgs, chosen: string[]) => call("intake_start", { ...a, chosen, approved: true }),
};

/** Wait for a background job to finish and return its final state. */
export async function waitJob(kind: string): Promise<import("./types").JobState> {
  for (;;) {
    const s = await call<import("./types").JobState>("job_status", { kind });
    if (s.state !== "running" && s.state !== "paused") return s;
    await new Promise((r) => setTimeout(r, 500));
  }
}

// ---------- Part 3: batch tag editor, cue overview, USB / rekordbox prep ----------
export type TagField =
  | "title" | "artist" | "album" | "genre" | "year" | "original_year" | "bpm" | "key" | "energy" | "rating"
  | "mood" | "color" | "version_label" | "clean_explicit" | "record_label" | "event" | "notes";
export type TagValue = string | number | null;
export interface TagRow { id: number; file_name: string; present: boolean; values: Record<TagField, TagValue>; own: TagField[] }
export interface TagEdit { id: number; field: TagField; value: TagValue }
export interface TagBatch { id: number; label: string | null; edits: number; tracks: number; created_at: number; undone_at: number | null }
export interface CueMarker { kind: "cue" | "loop"; slot: number; start_ms: number; end_ms: number | null; color: string; name: string; locked: boolean }
export interface CueTrack {
  id: number; artist: string | null; title: string | null; file_name: string; readable: boolean;
  cues?: CueMarker[]; loops?: CueMarker[]; bpm_locked?: boolean; grid_bpm?: number | null; has_grid?: boolean;
}
export interface CueOverview { tracks: CueTrack[]; with_cues: number; without_cues: number; unreadable: number; note: string }
export interface UsbLayout { items: { track_id: number; folder: string }[]; playlists: { name: string; path: string; track_ids: number[] }[]; crates: number }

export const tagTools = {
  rows: (sel: Selection) => call<TagRow[]>("tag_rows", sel),
  apply: (edits: TagEdit[], label: string | null) => call<{ batch_id: number | null; changed: number; unchanged: number; missing: number }>("tag_batch_apply", { edits, label }),
  undo: (batch_id: number) => call<{ restored: number; kept_newer: number; tracks_gone: number }>("tag_batch_undo", { batch_id }),
  history: () => call<TagBatch[]>("tag_batch_history", { limit: 50 }),
  cues: (sel: Selection) => call<CueOverview>("cue_overview", sel),
  usbLayout: (crate_ids: number[]) => call<UsbLayout>("usb_layout", { crate_ids }),
};
