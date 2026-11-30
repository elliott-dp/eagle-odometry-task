#!/bin/bash
# Every command in the eagle-odometry image starts here: ROS and the built workspace are
# sourced, so ros2 finds lidar_odometry and its ProcessingStats message.
set -e
source /opt/ros/humble/setup.bash
source "$HOME/ws/install/setup.bash"
exec "$@"
