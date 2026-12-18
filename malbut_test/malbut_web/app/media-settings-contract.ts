const UINT64_MAX = BigInt("18446744073709551615");

function isUint64Revision(value: unknown): value is string {
  return typeof value === "string" && /^[1-9][0-9]{0,19}$/.test(value)
    && BigInt(value) <= UINT64_MAX;
}

export type MediaSettingsReport = {
  runtimeId: string; sequence: string; requestedRevision: string; applied: boolean;
  cameraEnabled: boolean; microphoneEnabled: boolean; monitoringEnabled: boolean;
  reasonCode: "applied" | "local_media_unavailable"; reportAgeS: number;
};

export function parseMediaSettingsReport(value: unknown): MediaSettingsReport | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const row = value as Record<string, unknown>;
  const keys = ["runtimeId", "sequence", "requestedRevision", "applied", "cameraEnabled",
    "microphoneEnabled", "monitoringEnabled", "reasonCode", "reportAgeS"];
  if (Object.keys(row).length !== keys.length || Object.keys(row).some((key) => !keys.includes(key)) ||
    typeof row.runtimeId !== "string" || !/^[A-Za-z0-9_.:-]{1,128}$/.test(row.runtimeId) ||
    !isUint64Revision(row.sequence) || !isUint64Revision(row.requestedRevision) ||
    ["applied", "cameraEnabled", "microphoneEnabled", "monitoringEnabled"].some((key) => typeof row[key] !== "boolean") ||
    !["applied", "local_media_unavailable"].includes(row.reasonCode as string) ||
    row.applied !== (row.reasonCode === "applied") || typeof row.reportAgeS !== "number" ||
    !Number.isFinite(row.reportAgeS) || row.reportAgeS < 0) return null;
  return Object.fromEntries(keys.map((key) => [key, row[key]])) as MediaSettingsReport;
}
