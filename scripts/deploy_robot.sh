#!/usr/bin/env bash
set -euo pipefail

# Convenience wrapper run from your Mac to deploy to the robot in one command.
# Examples:
#   ./scripts/deploy_robot.sh                       # pull on robot, full build, start cloud+Bringup
#   ./scripts/deploy_robot.sh --skip-speech         # fast build (MALBUT_BUILD_SPEECH=0)
#   ./scripts/deploy_robot.sh --local --skip-speech # rsync local malbut_test/ directly + fast build
#   ./scripts/deploy_robot.sh --local --sync-only   # rsync local malbut_test/ + restart only (seconds)
#   ./scripts/deploy_robot.sh --wan                 # connect via malbut-wan instead of malbut-lan

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_ALIAS="malbut-lan"
PUSH_LOCAL=0
DEPLOY_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --wan)
      HOST_ALIAS="malbut-wan"
      shift
      ;;
    --lan)
      HOST_ALIAS="malbut-lan"
      shift
      ;;
    --host)
      [[ $# -ge 2 ]] || { echo "--host requires an SSH host alias" >&2; exit 2; }
      HOST_ALIAS="$2"
      shift 2
      ;;
    --local)
      PUSH_LOCAL=1
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./scripts/deploy_robot.sh [options] [-- malbut-deploy args]

Options:
  --lan            Connect via 'malbut-lan' (default, 192.168.0.86)
  --wan            Connect via 'malbut-wan' (169.211.171.146:2222)
  --host <alias>   Connect via a custom SSH host alias
  --local          Rsync local malbut_test/ to ~/malbut/malbut_test/ on robot first (implies --no-pull)
  --branch <name>  Passed to robot malbut-deploy
  --no-pull        Passed to robot malbut-deploy
  --skip-speech    Passed to robot malbut-deploy (MALBUT_BUILD_SPEECH=0)
  --sync-only      Passed to robot malbut-deploy (skip build.sh, restart only)
  --no-restart     Passed to robot malbut-deploy
EOF
      exit 0
      ;;
    *)
      DEPLOY_ARGS+=("$1")
      shift
      ;;
  esac
done

if [[ "$PUSH_LOCAL" -eq 1 ]]; then
  echo ">>> Rsyncing local malbut_test/ -> ${HOST_ALIAS}:~/malbut/malbut_test/"
  rsync -az --delete \
    --exclude '__pycache__' \
    --exclude '.pytest_cache' \
    --exclude 'malbut_web/node_modules' \
    --exclude 'malbut_web/.next' \
    "$REPO_ROOT/malbut_test/" "${HOST_ALIAS}:/home/ubuntu/malbut/malbut_test/"
  DEPLOY_ARGS=("--no-pull" "${DEPLOY_ARGS[@]}")
fi

echo ">>> Running malbut-deploy on ${HOST_ALIAS}..."
if [[ ${#DEPLOY_ARGS[@]} -gt 0 ]]; then
  ssh -t "$HOST_ALIAS" "~/.local/bin/malbut-deploy" "${DEPLOY_ARGS[@]}"
else
  ssh -t "$HOST_ALIAS" "~/.local/bin/malbut-deploy"
fi
