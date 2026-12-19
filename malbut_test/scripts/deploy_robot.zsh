#!/usr/bin/env zsh
set -e

REPO_DIR="${MALBUT_REPO_DIR:-$HOME/malbut}"
ROS_WS_DIR="${MALBUT_ROS_WS_DIR:-$HOME/ros2_ws}"
ROS_SRC_DIR="$ROS_WS_DIR/src/malbut"

BRANCH=""
DO_PULL=1
BUILD_SPEECH=1
SYNC_ONLY=0
DO_RESTART=1

usage() {
  cat <<'EOF'
Usage: malbut-deploy [options]

Options:
  --branch <name>  Switch to <name> and pull --ff-only from origin/<name>
  --no-pull        Skip git pull (deploy the current local checkout in ~/malbut)
  --skip-speech    Build with MALBUT_BUILD_SPEECH=0 (skip whisper.cpp cmake/pip; checks ABI)
  --sync-only      Skip build.sh (rsync malbut_test/ and restart malbut-cloud only)
  --no-restart     Do not restart malbut-cloud.service after build/sync
  -h, --help       Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --branch)
      [[ $# -ge 2 ]] || { print -u2 "--branch requires a branch name"; exit 2; }
      BRANCH="$2"
      shift 2
      ;;
    --no-pull)
      DO_PULL=0
      shift
      ;;
    --skip-speech)
      BUILD_SPEECH=0
      shift
      ;;
    --sync-only)
      SYNC_ONLY=1
      shift
      ;;
    --no-restart)
      DO_RESTART=0
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      print -u2 "Unknown option: $1"
      usage >&2
      exit 2
      ;;
  esac
done

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=${XDG_RUNTIME_DIR}/bus}"

cd "$REPO_DIR"

if [[ "$DO_PULL" -eq 1 ]]; then
  if [[ -n "$BRANCH" ]]; then
    print ">>> Switching to branch '$BRANCH' and pulling from origin..."
    git switch "$BRANCH"
    git pull --ff-only origin "$BRANCH"
  else
    CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
    if UPSTREAM="$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)"; then
      print ">>> Pulling '$CURRENT_BRANCH' from '$UPSTREAM'..."
      git pull --ff-only
    else
      print ">>> Branch '$CURRENT_BRANCH' has no upstream; skipping git pull."
    fi
  fi
fi

test -f "$REPO_DIR/malbut_test/build.sh"
test ! -L "$ROS_SRC_DIR"

if systemctl --user is-active --quiet malbut-cloud.service 2>/dev/null; then
  print ">>> Stopping malbut-cloud.service cleanly before sync/build..."
  systemctl --user stop malbut-cloud.service
fi

print ">>> Syncing malbut_test/ -> $ROS_SRC_DIR/"
rsync -a --delete "$REPO_DIR/malbut_test/" "$ROS_SRC_DIR/"

if [[ -f "$ROS_SRC_DIR/scripts/install_robot_services.sh" ]]; then
  bash "$ROS_SRC_DIR/scripts/install_robot_services.sh" --refresh-only
fi

if [[ "$SYNC_ONLY" -eq 0 ]]; then
  print ">>> Building robot workspace (MALBUT_BUILD_SPEECH=$BUILD_SPEECH)..."
  source /opt/ros/humble/setup.zsh
  source "$ROS_WS_DIR/install/setup.zsh"
  MALBUT_BUILD_SPEECH="$BUILD_SPEECH" \
    taskset -c 0,1,2 bash "$ROS_SRC_DIR/build.sh" \
      --executor sequential \
      --cmake-args -DBUILD_TESTING=OFF
else
  print ">>> Skipping build.sh (--sync-only)"
fi

if systemctl --user list-unit-files malbut-resource-viewer.service >/dev/null 2>&1; then
  if ! systemctl --user is-active --quiet malbut-resource-viewer.service; then
    print ">>> Starting malbut-resource-viewer.service..."
    systemctl --user start malbut-resource-viewer.service
  fi
fi

if [[ "$DO_RESTART" -eq 1 ]]; then
  print ">>> Starting malbut-cloud.service (with auto_bringup)..."
  systemctl --user restart malbut-cloud.service
  sleep 2
  systemctl --user --no-pager -l status malbut-cloud.service || true
  print ">>> Follow logs: tail -f ~/.ros/malbut/cloud-service.log"
fi
