# Two images from one file:
#   docker build -t eagle-odometry .                  the odometry built and ready to run (run.sh uses it)
#   docker build --target dev -t ros-humble-dev .     the development image, without the code (CLion)

# ---------- dev: ROS 2 Humble with the tools to build and debug the code ----------
FROM ros:humble AS dev

ENV ROS_DISTRO=humble \
    ROS_VERSION=2 \
    ROS_PYTHON_VERSION=3 \
    AMENT_PREFIX_PATH=/opt/ros/humble \
    CMAKE_PREFIX_PATH=/opt/ros/humble \
    PATH=/opt/ros/humble/bin:$PATH \
    LD_LIBRARY_PATH=/opt/ros/humble/lib:/opt/ros/humble/lib/aarch64-linux-gnu \
    PYTHONPATH=/opt/ros/humble/local/lib/python3.10/dist-packages:/opt/ros/humble/lib/python3.10/site-packages

ARG DEBIAN_FRONTEND=noninteractive
ARG USERNAME=eagle
ARG USER_UID=1000
ARG USER_GID=1000

RUN apt-get update && apt-get install -y --no-install-recommends \
        ros-humble-desktop \
        build-essential cmake ninja-build gdb git clang-format \
        python3-pip python3-colcon-common-extensions python3-rosdep \
        libpcl-dev libeigen3-dev \
        ros-humble-pcl-conversions \
        ros-humble-pcl-ros \
        ros-humble-tf2-eigen \
        ros-humble-tf2-sensor-msgs \
        ros-humble-tf2-tools \
        ros-humble-rqt-graph \
        ros-humble-rqt-reconfigure \
        xserver-xephyr \
        sudo \
    && rm -rf /var/lib/apt/lists/*

RUN groupadd --gid ${USER_GID} ${USERNAME} \
    && useradd --uid ${USER_UID} --gid ${USER_GID} -m -s /bin/bash ${USERNAME} \
    && echo "${USERNAME} ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/${USERNAME} \
    && echo "source /opt/ros/humble/setup.bash" >> /home/${USERNAME}/.bashrc

USER ${USERNAME}
WORKDIR /home/${USERNAME}/ws
CMD ["bash"]

# ---------- runtime (the default): the dev image with the odometry built in ----------
FROM dev AS runtime
ARG USERNAME=eagle

USER root
# Bags recorded as .mcap need this storage plugin (Humble only ships sqlite3 by default).
# /tmp/.X11-unix: where Xephyr puts its socket when RViz is drawn inside the container (macOS).
RUN apt-get update && apt-get install -y --no-install-recommends ros-humble-rosbag2-storage-mcap \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p -m 1777 /tmp/.X11-unix
COPY docker/entrypoint.sh docker/run_in_container.sh /opt/eagle/
RUN chmod 755 /opt/eagle/*.sh

USER ${USERNAME}
COPY --chown=${USERNAME}:${USERNAME} eagle_perception/src /home/${USERNAME}/ws/src
# PCL makes each compiler process need about 1.5 GB: one at a time fits a 4 GB Docker VM.
# With more memory: docker build --build-arg BUILD_JOBS=4 -t eagle-odometry .
ARG BUILD_JOBS=1
RUN . /opt/ros/humble/setup.sh \
    && MAKEFLAGS=-j${BUILD_JOBS} colcon build --parallel-workers 1 --event-handlers console_cohesion+ \
         --cmake-args -DCMAKE_BUILD_TYPE=Release \
    && rm -rf build log

ENTRYPOINT ["/opt/eagle/entrypoint.sh"]
CMD ["bash"]
