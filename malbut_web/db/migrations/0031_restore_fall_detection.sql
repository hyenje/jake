-- Forward-only restoration of fall detection tables, settings columns/triggers,
-- and key-health constraint after 0030_remove_fall_detection.sql.
-- Preserves all existing non-fall user, map, and service-key data.

ALTER TABLE device_state
  ADD COLUMN IF NOT EXISTS fall_enabled BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS fall_cloud_consent BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS fall_settings_revision NUMERIC(20,0) NOT NULL DEFAULT 1
    CHECK (fall_settings_revision BETWEEN 1 AND 18446744073709551615),
  ADD COLUMN IF NOT EXISTS fall_settings_saved_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP;

CREATE TABLE IF NOT EXISTS fall_settings_versions (
  device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  revision NUMERIC(20,0) NOT NULL CHECK (revision BETWEEN 1 AND 18446744073709551615),
  enabled BOOLEAN NOT NULL,
  camera_enabled BOOLEAN NOT NULL,
  cloud_consent BOOLEAN NOT NULL,
  saved_at TIMESTAMPTZ NOT NULL,
  PRIMARY KEY (device_id, revision)
);

CREATE OR REPLACE FUNCTION advance_fall_settings_revision() RETURNS TRIGGER AS $$
BEGIN
  IF ROW(NEW.camera_enabled, NEW.fall_enabled, NEW.fall_cloud_consent)
      IS DISTINCT FROM ROW(OLD.camera_enabled, OLD.fall_enabled, OLD.fall_cloud_consent) THEN
    NEW.fall_settings_revision := OLD.fall_settings_revision + 1;
    NEW.fall_settings_saved_at := clock_timestamp();
  ELSE
    NEW.fall_settings_revision := OLD.fall_settings_revision;
    NEW.fall_settings_saved_at := OLD.fall_settings_saved_at;
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS device_fall_settings_revision ON device_state;
CREATE TRIGGER device_fall_settings_revision BEFORE UPDATE ON device_state
  FOR EACH ROW EXECUTE FUNCTION advance_fall_settings_revision();

CREATE OR REPLACE FUNCTION record_fall_settings_version() RETURNS TRIGGER AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.fall_settings_revision = OLD.fall_settings_revision THEN
    RETURN NEW;
  END IF;
  INSERT INTO fall_settings_versions(device_id, revision, enabled, camera_enabled, cloud_consent, saved_at)
    VALUES(NEW.device_id, NEW.fall_settings_revision, NEW.fall_enabled,
           NEW.camera_enabled = 1, NEW.fall_cloud_consent, NEW.fall_settings_saved_at)
    ON CONFLICT DO NOTHING;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS device_fall_settings_history ON device_state;
CREATE TRIGGER device_fall_settings_history AFTER INSERT OR UPDATE ON device_state
  FOR EACH ROW EXECUTE FUNCTION record_fall_settings_version();

INSERT INTO fall_settings_versions(device_id, revision, enabled, camera_enabled, cloud_consent, saved_at)
  SELECT device_id, fall_settings_revision, fall_enabled, camera_enabled = 1,
         fall_cloud_consent, fall_settings_saved_at FROM device_state
  ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS fall_settings_reports (
  device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  bridge_runtime_id TEXT NOT NULL,
  manager_runtime_id TEXT NOT NULL,
  sequence NUMERIC(20,0) NOT NULL CHECK (sequence BETWEEN 1 AND 18446744073709551615),
  requested_revision NUMERIC(20,0) NOT NULL,
  payload_json TEXT NOT NULL,
  first_report_age_s DOUBLE PRECISION NOT NULL CHECK (first_report_age_s >= 0 AND first_report_age_s < 'Infinity'::float8),
  received_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (device_id, bridge_runtime_id, manager_runtime_id, sequence),
  FOREIGN KEY (device_id, requested_revision) REFERENCES fall_settings_versions(device_id, revision)
);
CREATE INDEX IF NOT EXISTS fall_settings_reports_recent_idx
  ON fall_settings_reports(device_id, received_at DESC);

CREATE TABLE IF NOT EXISTS fall_incidents (
  device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  incident_id TEXT NOT NULL,
  boot_id TEXT,
  latest_sequence BIGINT NOT NULL DEFAULT 0,
  evidence_revision INTEGER,
  state TEXT CHECK (state IS NULL OR state IN ('verifying','recheck_required','help_required','resolved')),
  fall_seen BOOLEAN NOT NULL DEFAULT FALSE,
  assessment TEXT,
  answer TEXT,
  notification_rank INTEGER NOT NULL DEFAULT 0 CHECK (notification_rank BETWEEN 0 AND 3),
  occurred_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  origin TEXT NOT NULL DEFAULT 'robot',
  review_state TEXT NOT NULL DEFAULT 'open',
  closed_at TIMESTAMPTZ,
  closed_by TEXT,
  closed_labels JSONB,
  reopened_at TIMESTAMPTZ,
  unacknowledged_since TIMESTAMPTZ,
  reported_by TEXT,
  reported_moment_at TIMESTAMPTZ,
  report_memo TEXT CHECK (report_memo IS NULL OR char_length(report_memo) <= 500),
  PRIMARY KEY (device_id, incident_id),
  CONSTRAINT fall_incidents_origin_check CHECK (
    (origin = 'robot' AND boot_id IS NOT NULL AND state IS NOT NULL AND evidence_revision IS NOT NULL)
    OR (origin = 'user_report' AND reported_by IS NOT NULL AND reported_moment_at IS NOT NULL
        AND boot_id IS NULL AND state IS NULL)
  ),
  CONSTRAINT fall_incidents_review_state_check CHECK (
    (review_state = 'open' AND closed_at IS NULL)
    OR (review_state = 'closed' AND closed_at IS NOT NULL AND closed_by IS NOT NULL)
  )
);
CREATE INDEX IF NOT EXISTS fall_incidents_recent_idx
  ON fall_incidents(device_id, updated_at DESC);

CREATE TABLE IF NOT EXISTS fall_incident_events (
  device_id TEXT NOT NULL,
  event_id TEXT NOT NULL,
  incident_id TEXT NOT NULL,
  sequence BIGINT NOT NULL CHECK (sequence > 0),
  payload_json TEXT NOT NULL,
  received_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (device_id, event_id),
  UNIQUE (device_id, incident_id, sequence),
  FOREIGN KEY (device_id, incident_id) REFERENCES fall_incidents(device_id, incident_id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS fall_push_outbox (
  device_id TEXT NOT NULL,
  notification_id TEXT NOT NULL,
  incident_id TEXT NOT NULL,
  level TEXT NOT NULL CHECK (level IN ('info','check','urgent')),
  reason TEXT NOT NULL,
  occurred_at TIMESTAMPTZ NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','accepted','superseded')),
  attempt_count INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  lease_id TEXT,
  lease_until TIMESTAMPTZ,
  subscription_results JSONB NOT NULL DEFAULT '{}',
  last_error TEXT,
  accepted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  check_round INTEGER NOT NULL DEFAULT 1 CHECK (check_round >= 1),
  PRIMARY KEY (device_id, notification_id),
  CONSTRAINT fall_push_outbox_incident_reason_round_key UNIQUE (device_id, incident_id, reason, check_round),
  FOREIGN KEY (device_id, notification_id) REFERENCES fall_incident_events(device_id, event_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS fall_push_due_idx ON fall_push_outbox(status, next_attempt_at);

CREATE TABLE IF NOT EXISTS fall_incident_clips (
  device_id TEXT NOT NULL,
  incident_id TEXT NOT NULL,
  segment_index INTEGER NOT NULL CHECK (segment_index BETWEEN 0 AND 31),
  revision INTEGER NOT NULL CHECK (revision >= 1),
  boot_id TEXT,
  start_at TIMESTAMPTZ NOT NULL,
  end_at TIMESTAMPTZ NOT NULL,
  anchor_kinds JSONB NOT NULL,
  found_down BOOLEAN NOT NULL DEFAULT FALSE,
  clock_stepped BOOLEAN NOT NULL DEFAULT FALSE,
  payload_json TEXT,
  received_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (device_id, incident_id, segment_index),
  CHECK (end_at > start_at AND end_at - start_at <= INTERVAL '125 seconds'),
  FOREIGN KEY (device_id, incident_id) REFERENCES fall_incidents(device_id, incident_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS fall_incident_clips_time_idx
  ON fall_incident_clips(device_id, start_at);

CREATE TABLE IF NOT EXISTS fall_incident_opinions (
  device_id TEXT NOT NULL,
  incident_id TEXT NOT NULL,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  label TEXT NOT NULL CHECK (label IN ('fall', 'suspected_fall', 'normal')),
  memo TEXT CHECK (memo IS NULL OR char_length(memo) <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (device_id, incident_id, user_id),
  FOREIGN KEY (device_id, incident_id) REFERENCES fall_incidents(device_id, incident_id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS fall_incident_activity (
  id BIGSERIAL PRIMARY KEY,
  device_id TEXT NOT NULL,
  incident_id TEXT NOT NULL,
  actor_user_id TEXT NOT NULL,
  action TEXT NOT NULL CHECK (action IN ('reported', 'opinion_set', 'opinion_cleared', 'closed', 'reopened')),
  label TEXT CHECK (label IS NULL OR label IN ('fall', 'suspected_fall', 'normal')),
  memo TEXT CHECK (memo IS NULL OR char_length(memo) <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  FOREIGN KEY (device_id, incident_id) REFERENCES fall_incidents(device_id, incident_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS fall_incident_activity_incident_idx
  ON fall_incident_activity(device_id, incident_id, created_at);

CREATE TABLE IF NOT EXISTS fall_web_notices (
  device_id TEXT NOT NULL,
  notice_id TEXT NOT NULL,
  incident_id TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('resend', 'reopen')),
  cycle_key TEXT NOT NULL,
  round INTEGER NOT NULL CHECK (round BETWEEN 1 AND 3),
  level TEXT NOT NULL CHECK (level IN ('check', 'urgent')),
  reason TEXT NOT NULL,
  occurred_at TIMESTAMPTZ NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'canceled')),
  attempt_count INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  lease_id TEXT,
  lease_until TIMESTAMPTZ,
  subscription_results JSONB NOT NULL DEFAULT '{}',
  last_error TEXT,
  accepted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (device_id, notice_id),
  UNIQUE (device_id, incident_id, cycle_key, round),
  FOREIGN KEY (device_id, incident_id) REFERENCES fall_incidents(device_id, incident_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS fall_web_notices_due_idx ON fall_web_notices(status, next_attempt_at);

CREATE TABLE IF NOT EXISTS fall_cloud_keys (
  device_id TEXT PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE,
  key_version INTEGER NOT NULL CHECK (key_version >= 0),
  ciphertext TEXT,
  last4 TEXT CHECK (last4 IS NULL OR char_length(last4) <= 4),
  updated_by TEXT NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  robot_model TEXT CHECK (robot_model IS NULL OR robot_model ~ '^[A-Za-z0-9_.:-]{1,100}$'),
  robot_model_reported_at TIMESTAMPTZ,
  robot_key_version INTEGER,
  robot_key_fetched_at TIMESTAMPTZ,
  CHECK ((ciphertext IS NULL) = (last4 IS NULL))
);

CREATE TABLE IF NOT EXISTS fall_ai_reviews (
  device_id TEXT NOT NULL,
  review_id TEXT NOT NULL,
  incident_id TEXT NOT NULL,
  requested_by TEXT NOT NULL,
  moment_at TIMESTAMPTZ NOT NULL,
  status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'running', 'completed', 'failed')),
  attempt_count INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  lease_id TEXT,
  lease_until TIMESTAMPTZ,
  model TEXT,
  frame_count INTEGER CHECK (frame_count IS NULL OR frame_count BETWEEN 0 AND 12),
  history_incomplete BOOLEAN,
  assessment TEXT CHECK (assessment IS NULL OR
    assessment IN ('observed_fall', 'suspected_fall', 'normal_activity', 'unobservable')),
  explanation TEXT CHECK (explanation IS NULL OR char_length(explanation) <= 1000),
  error_code TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  completed_at TIMESTAMPTZ,
  PRIMARY KEY (device_id, review_id),
  FOREIGN KEY (device_id, incident_id) REFERENCES fall_incidents(device_id, incident_id) ON DELETE CASCADE,
  CHECK (status <> 'completed' OR assessment IS NOT NULL)
);
CREATE UNIQUE INDEX IF NOT EXISTS fall_ai_reviews_one_active_idx
  ON fall_ai_reviews(device_id, incident_id)
  WHERE status IN ('queued', 'running');
CREATE INDEX IF NOT EXISTS fall_ai_reviews_due_idx
  ON fall_ai_reviews(status, next_attempt_at);

CREATE TABLE IF NOT EXISTS fall_ai_questions (
  device_id TEXT NOT NULL,
  question_id TEXT NOT NULL,
  review_id TEXT NOT NULL,
  asked_by TEXT NOT NULL,
  question TEXT NOT NULL CHECK (char_length(question) BETWEEN 1 AND 500),
  include_context BOOLEAN NOT NULL DEFAULT TRUE,
  status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'running', 'completed', 'failed')),
  attempt_count INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  lease_id TEXT,
  lease_until TIMESTAMPTZ,
  answer TEXT CHECK (answer IS NULL OR char_length(answer) <= 2000),
  error_code TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  completed_at TIMESTAMPTZ,
  PRIMARY KEY (device_id, question_id),
  FOREIGN KEY (device_id, review_id) REFERENCES fall_ai_reviews(device_id, review_id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX IF NOT EXISTS fall_ai_questions_one_active_idx
  ON fall_ai_questions(device_id, review_id)
  WHERE status IN ('queued', 'running');

CREATE TABLE IF NOT EXISTS fall_incident_people (
  device_id TEXT NOT NULL,
  incident_id TEXT NOT NULL,
  segment_index INTEGER NOT NULL,
  revision INTEGER NOT NULL CHECK (revision >= 1),
  payload_json TEXT NOT NULL,
  received_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (device_id, incident_id, segment_index),
  FOREIGN KEY (device_id, incident_id, segment_index)
    REFERENCES fall_incident_clips(device_id, incident_id, segment_index) ON DELETE CASCADE
);

ALTER TABLE device_key_health DROP CONSTRAINT IF EXISTS device_key_health_service_check;
ALTER TABLE device_key_health ADD CONSTRAINT device_key_health_service_check
  CHECK (service IN ('openai', 'kma', 'fall'));
