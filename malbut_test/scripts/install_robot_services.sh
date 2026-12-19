#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SYSTEMD_USER_DIR="$HOME/.config/systemd/user"
CONFIG_DIR="$HOME/.config/malbut"
BIN_DIR="$HOME/.local/bin"

REFRESH_ONLY=0
if [[ "${1:-}" == "--refresh-only" ]]; then
  REFRESH_ONLY=1
fi

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=${XDG_RUNTIME_DIR}/bus}"

mkdir -p "$SYSTEMD_USER_DIR" "$CONFIG_DIR" "$BIN_DIR" "$HOME/.ros/malbut"
chmod 700 "$CONFIG_DIR"

chmod +x \
  "$SCRIPT_DIR/run_cloud.zsh" \
  "$SCRIPT_DIR/run_resource_viewer.zsh" \
  "$SCRIPT_DIR/deploy_robot.zsh" \
  "$SCRIPT_DIR/install_robot_services.sh"

install -m 644 "$SCRIPT_DIR/systemd/malbut-cloud.service" "$SYSTEMD_USER_DIR/malbut-cloud.service"
install -m 644 "$SCRIPT_DIR/systemd/malbut-resource-viewer.service" "$SYSTEMD_USER_DIR/malbut-resource-viewer.service"
ln -sfn "$SCRIPT_DIR/deploy_robot.zsh" "$BIN_DIR/malbut-deploy"

# Ensure non-interactive SSH zsh sessions find ~/.local/bin (e.g. `ssh malbut-lan malbut-deploy`).
ZSHENV="$HOME/.zshenv"
PATH_LINE='export PATH="$HOME/.local/bin:$PATH"'
if [[ ! -f "$ZSHENV" ]] || ! grep -Fqx "$PATH_LINE" "$ZSHENV"; then
  printf '\n%s\n' "$PATH_LINE" >> "$ZSHENV"
fi

CLOUD_ENV="$CONFIG_DIR/cloud.env"
if [[ ! -f "$CLOUD_ENV" ]]; then
  cat > "$CLOUD_ENV" <<'EOF'
# Malbut cloud service configuration (sourced by run_cloud.zsh).
# OPENAI_API_KEY is also loaded from ~/.config/malbut/openai.env if present.
export HOMECAM_BACKEND_URL="https://jake.hyenje29.click"
export HOMECAM_DEVICE_TOKEN_FILE="$HOME/.config/malbut/device-token"
export HOMECAM_AUTO_BRINGUP="true"
export HOMECAM_AUTO_BRINGUP_MODE="mapping"
export HOMECAM_AUTO_BRINGUP_MAP=""
EOF
  chmod 600 "$CLOUD_ENV"
fi

systemctl --user daemon-reload

if [[ "$REFRESH_ONLY" -eq 0 ]]; then
  systemctl --user enable --now malbut-resource-viewer.service
  echo "Installed user services in $SYSTEMD_USER_DIR and $BIN_DIR/malbut-deploy"
  echo "  - malbut-resource-viewer.service: enabled & started (port 8766)"
  echo "  - malbut-cloud.service: installed (start with 'systemctl --user start malbut-cloud' or 'malbut-deploy')"
  echo "  - Optional boot auto-start for cloud: systemctl --user enable malbut-cloud.service"
fi
