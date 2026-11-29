"use client";

import type { ReactNode } from "react";

// 홈캠 설정: only the owner changes settings; shared users see the current state.

function Switch({ checked, disabled, label, onChange }: {
  checked: boolean; disabled: boolean; label: string; onChange: () => void;
}) {
  return (
    <button type="button" role="switch" aria-checked={checked} aria-label={label} disabled={disabled}
      className={`fall-switch ${checked ? "is-on" : ""}`} onClick={onChange}><span /></button>
  );
}

export function HomecamSettings({ isOwner, cameraEnabled, recordingEnabled, microphoneEnabled,
  settingBusy, onUpdateSetting, lastRow = null }: {
  isOwner: boolean;
  cameraEnabled: boolean;
  recordingEnabled: boolean;
  microphoneEnabled: boolean;
  settingBusy: boolean;
  onUpdateSetting: (key: "cameraEnabled" | "monitoringEnabled" | "microphoneEnabled", value: boolean) => void;
  /** 목록 마지막 줄(음성으로 홈캠 사용). */
  lastRow?: ReactNode;
}) {
  const rows: Array<{ title: string; desc: string; checked: boolean; needsCamera: boolean; onChange: () => void; busy: boolean }> = [
    { title: "카메라 사용", desc: "끄면 실시간 보기와 연속 녹화가 모두 멈춰요.", checked: cameraEnabled,
      needsCamera: false, busy: settingBusy, onChange: () => onUpdateSetting("cameraEnabled", !cameraEnabled) },
    { title: "연속 녹화", desc: "집 안 영상을 계속 저장해 7일 동안 다시 볼 수 있어요. 끄면 새 녹화만 멈춰요.",
      checked: recordingEnabled, needsCamera: true, busy: settingBusy,
      onChange: () => onUpdateSetting("monitoringEnabled", !recordingEnabled) },
    // 영상 소리는 실시간 보기에서만 소리를 보내고, 카메라가 꺼지면 실시간 보기를 열 수 없다.
    { title: "영상 소리", desc: "실시간 보기에서 집 안 소리도 함께 들려요.", checked: microphoneEnabled,
      needsCamera: true, busy: settingBusy, onChange: () => onUpdateSetting("microphoneEnabled", !microphoneEnabled) },
  ];

  return (
    <div className="fall-page fall-settings">
      <div className="fall-list-head"><div><h2>홈캠 설정</h2></div></div>
      <div className="fall-tl-body">
        {!isOwner && <div className="fall-settings-banner">설정은 소유자만 바꿀 수 있어요. 지금 상태만 보여요.</div>}

        <div className="fall-card fall-settings-list">
          {rows.map((row) => {
            const blocked = row.needsCamera && !cameraEnabled;
            const disabled = !isOwner || blocked || row.busy;
            return (
              <div key={row.title} className={`fall-settings-row ${!isOwner || blocked ? "is-dim" : ""}`}>
                <span>
                  <strong>{row.title}</strong>
                  <small>{blocked ? "카메라가 꺼져 있어 동작하지 않아요." : row.desc}</small>
                </span>
                <Switch checked={row.checked && !blocked} disabled={disabled} label={row.title} onChange={row.onChange} />
              </div>
            );
          })}
          {lastRow}
        </div>

        <div className="fall-card is-flat">
          <h2>저장된 영상</h2>
          <div className="fall-sub">녹화 영상은 7일 동안 보관되고, 그 뒤에는 자동으로 지워져요. &quot;연속 녹화&quot;를 끄면 앞으로의 저장만 멈추고, 이미 저장된 영상은 7일이 지나면 지워져요.</div>
        </div>
      </div>
    </div>
  );
}
