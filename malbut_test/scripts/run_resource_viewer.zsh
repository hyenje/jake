#!/usr/bin/env zsh
set -e

source /opt/ros/humble/setup.zsh
source "$HOME/ros2_ws/install/setup.zsh"
source "$HOME/ros2_ws/install/malbut_test/local_setup.zsh"

exec ros2 run malbut_resource_monitor resource_viewer \
  --host "${MALBUT_RESOURCE_VIEWER_HOST:-0.0.0.0}" \
  --port "${MALBUT_RESOURCE_VIEWER_PORT:-8766}" \
  "$@"
