-- Forward-only removal of fall detection, incident review, fall push, fall AI review, and fall demo feed.
DROP TRIGGER IF EXISTS device_fall_settings_history ON device_state;
DROP TRIGGER IF EXISTS device_fall_settings_revision ON device_state;
DROP FUNCTION IF EXISTS record_fall_settings_version();
DROP FUNCTION IF EXISTS advance_fall_settings_revision();

ALTER TABLE device_state
  DROP COLUMN IF EXISTS fall_enabled,
  DROP COLUMN IF EXISTS fall_cloud_consent,
  DROP COLUMN IF EXISTS fall_settings_revision,
  DROP COLUMN IF EXISTS fall_settings_saved_at;

DROP TABLE IF EXISTS demo_lines;
DROP TABLE IF EXISTS demo_sessions;

-- Drop all 13 fall_* tables in foreign-key dependency order.
DROP TABLE IF EXISTS fall_incident_people;
DROP TABLE IF EXISTS fall_incident_clips;
DROP TABLE IF EXISTS fall_incident_opinions;
DROP TABLE IF EXISTS fall_incident_activity;
DROP TABLE IF EXISTS fall_web_notices;
DROP TABLE IF EXISTS fall_ai_questions;
DROP TABLE IF EXISTS fall_ai_reviews;
DROP TABLE IF EXISTS fall_push_outbox;
DROP TABLE IF EXISTS fall_incident_events;
DROP TABLE IF EXISTS fall_incidents;
DROP TABLE IF EXISTS fall_settings_reports;
DROP TABLE IF EXISTS fall_settings_versions;
DROP TABLE IF EXISTS fall_cloud_keys;

DELETE FROM device_key_health WHERE service = 'fall';
ALTER TABLE device_key_health DROP CONSTRAINT IF EXISTS device_key_health_service_check;
ALTER TABLE device_key_health ADD CONSTRAINT device_key_health_service_check
  CHECK (service IN ('openai', 'kma'));
