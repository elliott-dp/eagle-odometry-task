#!/bin/bash
# Runs the lidar odometry on a bag, in Docker, and shows it in RViz. Needs only Docker.
#
#   ./run.sh BAG_FOLDER [options]
#
#   BAG_FOLDER      a ROS 2 bag: the folder with metadata.yaml and the .db3 or .mcap file
#   --rate R        playback speed (default 1)
#   --no-rviz       no window: only the node and the player, the odometry is printed
#   --config FILE   your own copy of eagle_perception/src/lidar_odometry/config/odometry.yaml,
#                   for a bag with another point cloud topic, other frames or other tuning
#   --build         build the image again first (after changing the code)
#
# The first run builds the eagle-odometry image, which takes a while. Ctrl-C stops everything.
# While it runs, the player can be paused and stepped from another terminal with
#   EAGLE_CONTAINER=eagle-odometry eagle_perception/src/lidar_odometry/tools/bag_ctl.sh pause
#
# Linux: RViz needs an X11 or Xwayland desktop.
# macOS: RViz needs XQuartz, with Settings > Security > "Allow connections from network
#        clients" ticked.
set -e
export PATH="$PATH:/usr/local/bin:/opt/homebrew/bin"   # docker, on a Mac
export DOCKER_CLI_HINTS=false

IMAGE=eagle-odometry
CONTAINER=eagle-odometry
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

BAG="" RATE=1 RVIZ=1 CONFIG="" BUILD=""
while [ $# -gt 0 ]; do
  case "$1" in
    --rate) RATE="${2:?--rate needs a number}"; shift ;;
    --no-rviz) RVIZ="" ;;
    --config) CONFIG="${2:?--config needs a file}"; shift ;;
    --build) BUILD=1 ;;
    -h|--help) usage ;;
    -*) echo "Unknown option $1"; usage 1 ;;
    *) BAG="$1" ;;
  esac
  shift
done

[ -n "$BAG" ] || usage 1
if [ ! -f "$BAG/metadata.yaml" ]; then
  echo "$BAG is not a ROS 2 bag folder: it has no metadata.yaml."
  echo "Give the folder, not the .db3 or .mcap file inside it (unzip it first if it is a .zip)."
  echo "A bag that lost its metadata.yaml gets it back with: ros2 bag reindex -s sqlite3 FOLDER"
  exit 1
fi
BAG="$(cd "$BAG" && pwd)"

command -v docker >/dev/null || { echo "Docker is not installed: https://docs.docker.com/get-docker/"; exit 1; }
docker info >/dev/null 2>&1 || {
  echo "Cannot talk to Docker: start Docker Desktop or the docker service"
  echo "(on Linux, your user may also need to be in the docker group)"
  exit 1
}
if [ -n "$(docker ps -q -f "name=^${CONTAINER}$")" ]; then
  echo "The odometry is already running in Docker. Stop it first: docker stop $CONTAINER"
  exit 1
fi

if [ -n "$BUILD" ] || ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "Building the $IMAGE image (the first time it downloads ROS 2 and takes a while)..."
  docker build -t "$IMAGE" "$REPO_DIR"
fi

RUN_ARGS=(--rm --init --name "$CONTAINER" -v "$BAG:/bag:ro")
LAUNCH_ARGS=("rate:=$RATE")
[ -t 0 ] && RUN_ARGS+=(-it)

if [ -n "$CONFIG" ]; then
  [ -f "$CONFIG" ] || { echo "No such file: $CONFIG"; exit 1; }
  RUN_ARGS+=(-v "$(cd "$(dirname "$CONFIG")" && pwd)/$(basename "$CONFIG"):/tmp/odometry.yaml:ro")
  LAUNCH_ARGS+=("config:=/tmp/odometry.yaml")
fi

case "$(uname -s)" in
  Darwin)
    # Docker Desktop's file sharing is too slow for the player: copy the bag in first.
    RUN_ARGS+=(-e EAGLE_COPY_BAG=1)
    if [ -n "$RVIZ" ]; then
      if [ "$(defaults read org.xquartz.X11 nolisten_tcp 2>/dev/null)" != "0" ]; then
        echo "RViz needs XQuartz (https://www.xquartz.org) to accept connections from Docker:"
        echo "XQuartz > Settings > Security > tick 'Allow connections from network clients',"
        echo "quit XQuartz with Cmd-Q, then run this again. Or add --no-rviz."
        exit 1
      fi
      open -g -a XQuartz
      # X forgets xhost grants when its last client leaves: wait for the window manager first.
      for _ in $(seq 20); do pgrep -x quartz-wm >/dev/null && break; sleep 0.5; done
      DISPLAY=:0 /opt/X11/bin/xhost +localhost >/dev/null || { echo "XQuartz is not answering"; exit 1; }
      RUN_ARGS+=(-e DISPLAY=host.docker.internal:0 -e EAGLE_XEPHYR=1)
    fi ;;
  *)
    if [ -n "$RVIZ" ]; then
      [ -n "${DISPLAY:-}" ] || { echo "No \$DISPLAY: run this from a desktop session, or add --no-rviz"; exit 1; }
      # Let local containers open windows on this display, only for as long as this runs.
      if command -v xhost >/dev/null && xhost +local: >/dev/null; then
        trap 'xhost -local: >/dev/null' EXIT
      fi
      RUN_ARGS+=(-e "DISPLAY=$DISPLAY" -v /tmp/.X11-unix:/tmp/.X11-unix)
      # The GPU when the container can reach it, software OpenGL otherwise.
      if [ -e /dev/dri ]; then RUN_ARGS+=(--device /dev/dri); else RUN_ARGS+=(-e LIBGL_ALWAYS_SOFTWARE=1); fi
    fi ;;
esac
[ -n "$RVIZ" ] || LAUNCH_ARGS+=("rviz:=false")

docker run "${RUN_ARGS[@]}" "$IMAGE" /opt/eagle/run_in_container.sh /bag "${LAUNCH_ARGS[@]}"
