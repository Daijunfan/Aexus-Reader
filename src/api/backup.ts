import { invoke } from "@tauri-apps/api/core";
import type { BackupManifest, BackupScheduleConfig } from "../types/aexus";

export interface BackupRun {
  outcome: string;
  status: BackupScheduleConfig;
  lastAttempt?: string | null;
  lastError?: string | null;
  report?: BackupManifest | null;
}

export interface RestorePreview {
  mode: "merge" | "replace";
  currentDigest: string;
  packageDigest: string;
  counts: Record<string, number>;
}

export interface RestoreReport {
  mode: RestorePreview["mode"];
  previousDatabasePath: string;
  documentIDs: Record<string,string>;
  studyIDs: Record<string,string>;
  folderIDs: Record<string,string>;
  versionIDs: Record<string,string>;
}

export const backup = {
  reveal: () => invoke<void>("reveal_library_database"),
  openRestored: (database:string) => invoke<void>("open_restored_library",{database}),
  schedule: (run=false) => invoke<BackupRun>("local_backup_schedule",{run}),
  preview: (bundlePath:string,action:RestorePreview["mode"]) =>
    invoke<RestorePreview>("preview_active_restore",{bundlePath,action}),
  apply: (bundlePath:string,preview:RestorePreview) =>
    invoke<RestoreReport>("apply_active_restore",{bundlePath,preview}),
};
