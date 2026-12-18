"use client";

import { useEffect, useRef, useState } from "react";

// 연속 녹화 타임라인: 최근 7일 안에 저장된 영상을 날짜·시각별로 재생한다.

type Timeline = {
  from: string;
  to: string;
  recordings: Array<{ startAt: string; endAt: string }>;
};

const DAYS = 7;
const WINDOW_MS = 10 * 60_000;
const ZOOM_MS = 2 * 60_000;

const pad = (n: number) => String(n).padStart(2, "0");
const hms = (ms: number) => {
  const d = new Date(ms);
  return `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`;
};
const nowMs = () => Date.now();
function todayStart() {
  const d = new Date(nowMs());
  d.setHours(0, 0, 0, 0);
  return d.getTime();
}
function dayStart(offset: number, today: number) {
  const d = new Date(today);
  d.setDate(d.getDate() - offset);
  return d.getTime();
}
function dayLabel(offset: number, today: number) {
  const d = new Date(dayStart(offset, today));
  const date = d.toLocaleDateString("ko-KR", { month: "long", day: "numeric" });
  return offset === 0 ? `오늘 (${date})` : offset === 1 ? `어제 (${date})` : date;
}
function dayOffsetOf(ms: number, today: number) {
  for (let offset = 0; offset < DAYS; offset += 1) if (ms >= dayStart(offset, today)) return offset;
  return DAYS - 1;
}
function parseClock(text: string, base: number) {
  const m = /^(\d{1,2}):(\d{2})(?::(\d{2}))?$/.exec(text.trim());
  if (!m || Number(m[1]) > 23 || Number(m[2]) > 59 || Number(m[3] ?? 0) > 59) return null;
  return base + ((Number(m[1]) * 60 + Number(m[2])) * 60 + Number(m[3] ?? 0)) * 1000;
}
const second = (ms: number) => Math.floor(ms / 1000) * 1000;

async function json(response: Response) {
  const body = await response.json().catch(() => ({}));
  if (!response.ok) {
    throw new Error(typeof body.error === "string" ? body.error : "요청을 처리하지 못했어요.");
  }
  return body;
}

export function RecordingTimelinePanel({ deviceId, momentAt, onBack }: {
  deviceId: string;
  momentAt?: string;
  onBack: () => void;
}) {
  const base = `/api/devices/${encodeURIComponent(deviceId)}`;
  const [today] = useState(todayStart);
  const [initial] = useState(() => second(momentAt ? Date.parse(momentAt) : nowMs() - 60_000));
  const [offset, setOffset] = useState(() => dayOffsetOf(initial, today));
  const [timeline, setTimeline] = useState<Timeline | null>(null);
  const [moment, setMoment] = useState(initial);
  const [momentText, setMomentText] = useState(hms(initial));
  const [windowStart, setWindowStart] = useState(initial - WINDOW_MS / 2);
  const [zoomStart, setZoomStart] = useState(initial - ZOOM_MS / 2);
  const [videoAt, setVideoAt] = useState<number | null>(null);
  const [videoMessage, setVideoMessage] = useState("");
  const videoRef = useRef<HTMLVideoElement>(null);
  const alignedRef = useRef(0);
  const typingRef = useRef(false);

  const day0 = dayStart(offset, today);
  const showsToday = offset === 0;
  const [loadedAt, setLoadedAt] = useState(0);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    let active = true;
    const from = new Date(day0).toISOString(), to = new Date(day0 + 86_400_000).toISOString();
    const askedAt = nowMs();
    void fetch(`${base}/recording-timeline?from=${encodeURIComponent(from)}&to=${encodeURIComponent(to)}`, { cache: "no-store" })
      .then(json).then((body) => {
        if (!active) return;
        setTimeline(body as Timeline);
        setLoadedAt(askedAt);
      })
      .catch(() => {
        if (active) setTimeline((current) => current?.from === from ? current : { from, to, recordings: [] });
      });
    return () => { active = false; };
  }, [base, day0, reload]);

  useEffect(() => {
    if (!showsToday) return;
    const timer = window.setInterval(() => setReload((count) => count + 1), 30_000);
    return () => window.clearInterval(timer);
  }, [showsToday]);

  useEffect(() => {
    if (showsToday && loadedAt && moment > loadedAt) window.queueMicrotask(() => setReload((count) => count + 1));
  }, [loadedAt, moment, showsToday]);

  useEffect(() => {
    const video = videoRef.current;
    if (!video) return;
    const controller = new AbortController();
    let dispose = () => undefined as void;
    const start = Math.max(windowStart, nowMs() - 7 * 86_400_000 + 60_000);
    const end = Math.min(start + WINDOW_MS, nowMs());
    const seekTo = () => {
      const target = (moment - alignedRef.current) / 1000;
      if (Number.isFinite(target) && target >= 0) video.currentTime = target;
      setVideoMessage("");
    };
    const track = () => { if (alignedRef.current > 0 && video.currentSrc) setVideoAt(alignedRef.current + video.currentTime * 1000); };
    const pick = () => {
      if (typingRef.current || !(alignedRef.current > 0 && video.currentSrc)) return;
      const at = second(alignedRef.current + video.currentTime * 1000);
      setMoment(at);
      setMomentText(hms(at));
    };
    video.addEventListener("loadedmetadata", seekTo);
    video.addEventListener("timeupdate", track);
    video.addEventListener("pause", pick);
    video.addEventListener("seeked", pick);
    alignedRef.current = 0;
    window.queueMicrotask(() => {
      setVideoAt(null);
      setVideoMessage(end <= start ? "이 시간의 녹화 영상이 없어요." : "녹화를 불러오는 중이에요…");
    });
    if (end <= start) return;
    void fetch(`${base}/recording-playback`, {
      method: "POST", signal: controller.signal, headers: { "content-type": "application/json" },
      body: JSON.stringify({ startAt: new Date(start).toISOString(), endAt: new Date(end).toISOString() }),
    }).then(json).then(async (body) => {
      alignedRef.current = Date.parse(body.alignedStartAt);
      if (video.canPlayType("application/vnd.apple.mpegurl")) { video.src = body.playbackUrl; video.load(); return; }
      const { default: Hls } = await import("hls.js");
      if (!Hls.isSupported()) throw new Error("이 브라우저에서는 녹화를 재생할 수 없어요.");
      const player = new Hls({ enableWorker: true });
      player.on(Hls.Events.ERROR, (_name, data) => { if (data.fatal) setVideoMessage("녹화를 재생하지 못했어요."); });
      player.loadSource(body.playbackUrl);
      player.attachMedia(video);
      dispose = () => player.destroy();
    }).catch((reason) => {
      if (!controller.signal.aborted) setVideoMessage(reason instanceof Error ? reason.message : "녹화를 불러오지 못했어요.");
    });
    return () => {
      controller.abort();
      dispose();
      video.removeEventListener("loadedmetadata", seekTo);
      video.removeEventListener("timeupdate", track);
      video.removeEventListener("pause", pick);
      video.removeEventListener("seeked", pick);
      video.pause();
      video.removeAttribute("src");
      video.load();
    };
    // The window, not every moment change, decides when to reload.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [base, windowStart]);

  const setCursor = (at: number) => {
    const clamped = second(Math.min(nowMs(), Math.max(dayStart(DAYS - 1, today), at)));
    setMoment(clamped);
    setMomentText(hms(clamped));
    if (clamped < windowStart || clamped > windowStart + WINDOW_MS) setWindowStart(clamped - WINDOW_MS / 2);
    if (clamped < zoomStart + 10_000 || clamped > zoomStart + ZOOM_MS - 25_000) setZoomStart(clamped - ZOOM_MS / 2);
    else if (videoRef.current && alignedRef.current) videoRef.current.currentTime = (clamped - alignedRef.current) / 1000;
  };
  const changeDay = (next: number) => {
    setOffset(next);
    setCursor(Math.min(nowMs(), dayStart(next, today) + 12 * 3600_000));
  };

  const percent = (ms: number) => Math.min(100, Math.max(0, ((ms - day0) / 86_400_000) * 100));
  const zoom = (ms: number) => Math.min(100, Math.max(0, ((ms - zoomStart) / ZOOM_MS) * 100));

  return (
    <div className="fall-page">
      <div className="fall-topbar fall-tl-top">
        <button type="button" className="fall-link" onClick={onBack}>‹ 돌아가기</button>
        <h1>연속 녹화</h1>
        <span />
      </div>
      <div className="fall-tl-body">
        <div className="fall-scene">
          <video ref={videoRef} controls playsInline />
          {videoMessage && <span className="fall-scene-hint" role="status">{videoMessage}</span>}
          <span className="fall-tl-clock">{dayLabel(dayOffsetOf(videoAt ?? moment, today), today).replace(/ \(.*\)/, "")} {hms(videoAt ?? moment)}</span>
        </div>

        <div className="fall-tl-days">
          <button type="button" disabled={offset >= DAYS - 1} onClick={() => changeDay(offset + 1)}>‹ 이전 날</button>
          <span>{dayLabel(offset, today)}</span>
          <button type="button" disabled={offset === 0} onClick={() => changeDay(offset - 1)}>다음 날 ›</button>
        </div>
        <p className="fall-hint is-center">최근 7일까지 볼 수 있어요</p>

        <div className="fall-card is-flat">
          <div className="fall-sub">24시간 녹화 구간</div>
          <div className="fall-tl-track" role="slider" tabIndex={0} aria-label="녹화 시각 고르기"
            aria-valuemin={0} aria-valuemax={1440} aria-valuenow={Math.round((moment - day0) / 60_000)}
            aria-valuetext={hms(moment)}
            onClick={(e) => {
              const box = e.currentTarget.getBoundingClientRect();
              setCursor(day0 + ((e.clientX - box.left) / box.width) * 86_400_000);
            }}
            onKeyDown={(e) => {
              if (e.key === "ArrowLeft") setCursor(moment - 60_000);
              if (e.key === "ArrowRight") setCursor(moment + 60_000);
            }}>
            <div className="fall-tl-gap">
              {timeline?.recordings.map((r) => (
                <div key={r.startAt} className="fall-tl-rec"
                  style={{ left: `${percent(Date.parse(r.startAt))}%`, width: `${Math.max(0.2, percent(Date.parse(r.endAt)) - percent(Date.parse(r.startAt)))}%` }} />
              ))}
            </div>
          </div>
          <div className="fall-tl-pointer-row" aria-hidden="true">
            <span className="fall-tl-pointer" style={{ left: `${percent(moment)}%` }}>▲</span>
          </div>
          <div className="fall-tl-ticks"><span>00시</span><span>06시</span><span>12시</span><span>18시</span><span>24시</span></div>
          <div className="fall-sub fall-tl-zoom-title">고른 시각 주변 2분</div>
          <div className="fall-tl-track is-zoom" role="slider" tabIndex={0} aria-label="고른 시각 주변 2분에서 시각 고르기"
            aria-valuemin={0} aria-valuemax={120} aria-valuenow={Math.round((moment - zoomStart) / 1000)}
            aria-valuetext={hms(moment)}
            onClick={(e) => {
              const box = e.currentTarget.getBoundingClientRect();
              setCursor(zoomStart + ((e.clientX - box.left) / box.width) * ZOOM_MS);
            }}
            onKeyDown={(e) => {
              if (e.key === "ArrowLeft") setCursor(moment - 1000);
              if (e.key === "ArrowRight") setCursor(moment + 1000);
            }}>
            <div className="fall-tl-gap">
              {timeline?.recordings.map((r) => {
                const a = zoom(Date.parse(r.startAt)), b = zoom(Date.parse(r.endAt));
                return b > a ? <div key={r.startAt} className="fall-tl-rec" style={{ left: `${a}%`, width: `${b - a}%` }} /> : null;
              })}
            </div>
            {Array.from({ length: 11 }, (_, index) => (
              <div key={index} className={`fall-tl-tick ${index === 5 ? "is-major" : ""}`} style={{ left: `${(index + 1) * (100 / 12)}%` }} />
            ))}
          </div>
          <div className="fall-tl-pointer-row" aria-hidden="true">
            <span className="fall-tl-pointer" style={{ left: `${zoom(moment)}%` }}>▲</span>
          </div>
          <div className="fall-tl-ticks">
            {[0, 60_000, ZOOM_MS].map((spanOffset) => <span key={spanOffset}>{hms(zoomStart + spanOffset)}</span>)}
          </div>
          <div className="fall-tl-legend">
            <span><i className="is-gap" />녹화 없음</span>
          </div>
          <label className="fall-tl-field">재생 시각 (시:분:초)
            <input type="text" inputMode="numeric" value={momentText}
              onFocus={() => { typingRef.current = true; }}
              onBlur={() => { typingRef.current = false; }}
              onChange={(e) => {
                setMomentText(e.target.value);
                const at = parseClock(e.target.value, day0);
                if (at !== null && at <= nowMs()) setCursor(at);
              }} />
          </label>
        </div>
      </div>
    </div>
  );
}
