import { getPostgresPool } from "./postgres";

// KVS storage sessions have a one-hour service boundary. A one-hour backend
// lease lets the device perform its own 50-minute soft refresh and 55-minute
// hard cutover instead of replacing both signaling credentials every five
// minutes. Heartbeats still extend a healthy session as a sliding lease.
export const MEDIA_SESSION_TTL_MS = 60 * 60 * 1000;

// Continuous recording retention window (7 days).
export const RECORDING_RETENTION_MS = 7 * 24 * 60 * 60 * 1000;

// Same window as "online": the robot reports about once a second.
export const RECORDING_REPORT_GRACE_MS = 30_000;

// A healthy storage heartbeat slides expires_at to now + TTL, so expires_at - TTL
// is the robot's last report that it was still recording.
const LAST_REPORT_SQL = `stream_sessions.expires_at - ${MEDIA_SESSION_TTL_MS} * INTERVAL '1 millisecond'`;

/**
 * When a recording really ended, as SQL with `stream_sessions` in scope; binds the
 * closing time twice. A robot that went quiet (power cut, crash) stopped recording
 * at its last report, not when the server noticed up to an hour later. One that
 * reported within the grace window recorded until now, so a session refresh
 * leaves no gap.
 */
export const RECORDING_END_SQL = `CASE
  WHEN ${LAST_REPORT_SQL} >= ?::timestamptz - ${RECORDING_REPORT_GRACE_MS} * INTERVAL '1 millisecond'
  THEN ?::timestamptz ELSE ${LAST_REPORT_SQL} END`;

/** The same rule for a recording still open: null while the robot is still reporting. */
export function quietRecordingEnd(expiresAt: string, nowMs: number) {
  const lastReport = Date.parse(expiresAt) - MEDIA_SESSION_TTL_MS;
  return lastReport >= nowMs - RECORDING_REPORT_GRACE_MS ? null : lastReport;
}

export type RecordingSpan = { start: number; end: number | null; streamArn: string };

function iso(value: unknown) {
  return value == null ? null : new Date(value as string).toISOString();
}

export async function recordingSpans(
  deviceId: string,
  from: string,
  to: string,
  now = Date.now(),
): Promise<RecordingSpan[]> {
  return (await getPostgresPool().query(
    `SELECT COALESCE(r.started_at,s.started_at) AS started_at,r.ended_at,r.kvs_stream_arn,s.expires_at
     FROM recording_sessions r
     JOIN stream_sessions s ON s.id=r.session_id
     WHERE s.device_id=$1 AND COALESCE(r.started_at,s.started_at)<$3
       AND (r.ended_at IS NULL OR r.ended_at>$2)`,
    [deviceId, from, to],
  )).rows.filter((row) => row.started_at !== null).map((row) => ({
    start: Date.parse(iso(row.started_at)!),
    // Still open: a robot that stopped reporting stopped recording then, even before the server closes it.
    end: row.ended_at === null ? quietRecordingEnd(iso(row.expires_at)!, now) : Date.parse(iso(row.ended_at)!),
    streamArn: row.kvs_stream_arn,
  }));
}

/**
 * One day of the continuous recording for the 연속 녹화 screen: recorded
 * spans (gaps are "녹화 없음"). Wall time, retention-bounded.
 */
export async function getRecordingTimeline(deviceId: string, from: string, to: string, now = Date.now()) {
  const start = Date.parse(from), end = Date.parse(to);
  if (!Number.isFinite(start) || !Number.isFinite(end) || end <= start || end - start > 26 * 3600_000 ||
      end < now - RECORDING_RETENTION_MS || start > now + 60_000) {
    throw new Error("RECORDING_TIMELINE_RANGE_INVALID");
  }
  const spans = (await recordingSpans(deviceId, from, to, now)).map((s) => ({
    startAt: new Date(Math.max(s.start, start)).toISOString(),
    endAt: new Date(Math.min(s.end ?? now, end)).toISOString(),
  })).filter((s) => s.endAt > s.startAt).sort((a, b) => a.startAt.localeCompare(b.startAt));
  return { from: new Date(start).toISOString(), to: new Date(end).toISOString(), recordings: spans };
}

/** Stream ARN of the recording that covers [from, to] on this device, if any. */
export async function recordingStreamFor(deviceId: string, from: string, to: string) {
  const spans = await recordingSpans(deviceId, from, to);
  return [...new Set(spans.map((s) => s.streamArn))];
}
