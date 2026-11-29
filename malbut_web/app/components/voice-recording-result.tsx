"use client";

import { useRouter } from "next/navigation";
import { RecordingTimelinePanel } from "./recording-timeline-panel";

export function VoiceRecordingResult({ deviceId, momentAt }: { deviceId: string; momentAt: string }) {
  const router = useRouter();
  const back = `/?device=${encodeURIComponent(deviceId)}&view=robot`;
  return <RecordingTimelinePanel deviceId={deviceId} momentAt={momentAt} onBack={() => router.push(back)} />;
}
