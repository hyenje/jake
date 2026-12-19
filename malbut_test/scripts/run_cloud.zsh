#!/usr/bin/env zsh
set -e

export PATH="/usr/local/bin:$HOME/.local/bin:$PATH"

if [[ -r "$HOME/ros2_ws/.robotrc" ]]; then
  source "$HOME/ros2_ws/.robotrc"
else
  source /opt/ros/humble/setup.zsh
  source "$HOME/ros2_ws/install/setup.zsh"
fi

source "$HOME/ros2_ws/install/malbut_test/local_setup.zsh"

# Load per-robot local environment files if present (cloud.env overrides earlier values).
for env_file in \
  "$HOME/.config/malbut/openai.env" \
  "$HOME/.config/malbut/weather.env" \
  "$HOME/.config/malbut/stt-silero-gate.zsh" \
  "$HOME/.config/malbut/cloud.env"
do
  [[ -r "$env_file" ]] && source "$env_file"
done

export HOMECAM_BACKEND_URL="${HOMECAM_BACKEND_URL:-https://jake.hyenje29.click}"
export HOMECAM_DEVICE_TOKEN_FILE="${HOMECAM_DEVICE_TOKEN_FILE:-$HOME/.config/malbut/device-token}"

if [[ ! -s "$HOMECAM_DEVICE_TOKEN_FILE" ]]; then
  print -u2 "Missing device token file: $HOMECAM_DEVICE_TOKEN_FILE"
  exit 1
fi

if [[ -z "${OPENAI_API_KEY:-}" && ! -s "$HOME/.config/malbut/keys/openai.key" ]]; then
  print -u2 "Missing OPENAI_API_KEY (set it in ~/.config/malbut/cloud.env or openai.env)"
  exit 1
fi

launch_args=(
  "auto_bringup:=${HOMECAM_AUTO_BRINGUP:-true}"
  "auto_bringup_mode:=${HOMECAM_AUTO_BRINGUP_MODE:-mapping}"
)
if [[ -n "${HOMECAM_AUTO_BRINGUP_MAP:-}" ]]; then
  launch_args+=("auto_bringup_map:=${HOMECAM_AUTO_BRINGUP_MAP}")
fi

exec ros2 launch malbut_bringup cloud.launch.py "${launch_args[@]}" "$@"
