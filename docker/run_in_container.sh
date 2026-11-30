#!/bin/bash
# Runs inside the eagle-odometry container; run.sh on the host starts it.
#
#   run_in_container.sh BAG [launch arguments, such as rate:=0.5 rviz:=false]
#
# EAGLE_COPY_BAG=1   play a copy of the bag on the container's own disk. Through Docker
#                    Desktop's file sharing (macOS) the player reads the bag too slowly at the
#                    start, sends a burst the node cannot queue, and the odometry loses track.
# EAGLE_XEPHYR=1     draw RViz into Xephyr, an X server inside the container, shown in a window
#                    on $DISPLAY. XQuartz (macOS) cannot give a container the OpenGL RViz needs;
#                    Xephyr only ever sends it finished pixels.
set -e
BAG="$1"
shift

if [ "${EAGLE_COPY_BAG:-0}" = 1 ]; then
  echo "Copying the bag into the container ($(du -sh "$BAG" | cut -f1))..."
  cp -r "$BAG" /tmp/bag
  BAG=/tmp/bag
fi

if [ "${EAGLE_XEPHYR:-0}" = 1 ]; then
  # 1400x820: the Window Geometry in rviz/odometry.rviz makes RViz fill it exactly.
  Xephyr :1 -screen 1400x820 -title "RViz (lidar_odometry)" -ac -br -noreset -nolisten tcp \
    -no-host-grab > /tmp/xephyr.log 2>&1 &
  for _ in $(seq 40); do [ -S /tmp/.X11-unix/X1 ] && break; sleep 0.25; done
  [ -S /tmp/.X11-unix/X1 ] || { echo "Xephyr did not start:"; cat /tmp/xephyr.log; exit 1; }
  export DISPLAY=:1 LIBGL_ALWAYS_SOFTWARE=1
fi

exec ros2 launch lidar_odometry odometry.launch.py bag:="$BAG" "$@"
