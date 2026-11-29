import { userCanViewDevice } from "../../../../../db/homecam";
import { getRecordingTimeline } from "../../../../../db/recording-end";
import { noStore } from "../../../../api-response";
import { getRequestUserId } from "../../../../server-auth";

export const dynamic = "force-dynamic";

/** 연속 녹화 화면: recorded spans for one day (?from=&to=, ≤ 26 h). */
export async function GET(request: Request, context: { params: Promise<{ deviceId: string }> }) {
  const userId = await getRequestUserId(request);
  if (!userId) return noStore({ error: "로그인이 필요합니다." }, 401);
  const { deviceId } = await context.params;
  if (!(await userCanViewDevice(deviceId, userId))) {
    return noStore({ error: "녹화 영상을 찾을 수 없습니다." }, 404);
  }
  const params = new URL(request.url).searchParams;
  const from = params.get("from") ?? "", to = params.get("to") ?? "";
  try {
    return noStore(await getRecordingTimeline(deviceId, from, to));
  } catch (error) {
    if (error instanceof Error && error.message === "RECORDING_TIMELINE_RANGE_INVALID") {
      return noStore({ error: "최근 7일 안의 하루를 골라 주세요." }, 400);
    }
    return noStore({ error: "녹화 기록을 불러오지 못했습니다." }, 503);
  }
}
