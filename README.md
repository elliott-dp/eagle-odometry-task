# eagle-odometry-task

LiDAR odometry for a car, as a ROS 2 Humble node. It reads `sensor_msgs/PointCloud2` scans and estimates the car's pose on the ground plane (x, y, yaw) by registering each scan against a map built from the previous ones. It publishes the odometry, the TF `odom -> base_link`, the trajectory and the accumulated map.

![RViz at the end of perception_bag](docs/rviz.png)

## Contents

- [Run it](#run-it)
- [Run other bags](#run-other-bags)
- [What it publishes](#what-it-publishes)
- [How it works](#how-it-works)
- [Results on perception_bag](#results-on-perception_bag)
- [Troubleshooting](#troubleshooting)
- [Development on macOS with CLion](#development-on-macos-with-clion)
- [AI Usage](#ai-usage)

## Run it

There are two ways. Both take the bag as an argument.

### With Docker (Linux, macOS, Windows with WSL)

Only Docker is needed. From the repository root:

```bash
./run.sh /path/to/bag_folder
```

The first run builds the `eagle-odometry` image: about 15 minutes, mostly downloading ROS 2. After that it starts in seconds. RViz opens, the bag plays, and Ctrl-C stops everything.

| Option          | Meaning                                                                                                                             |
| --------------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| `--rate R`      | Playback speed (default 1)                                                                                                          |
| `--no-rviz`     | No window: only the node and the player                                                                                             |
| `--config FILE` | Your own copy of [`odometry.yaml`](eagle_perception/src/lidar_odometry/config/odometry.yaml), see [Run other bags](#run-other-bags) |
| `--build`       | Build the image again, after changing the code                                                                                      |

For RViz:

- **Linux:** an X11 or Xwayland desktop. While it runs, `run.sh` allows local containers on the display with `xhost +local:`, and undoes it on exit.
- **macOS:** [XQuartz](https://www.xquartz.org), with **Settings > Security > Allow connections from network clients** ticked. Quit and reopen XQuartz after ticking it. RViz is drawn inside the container and shown in an XQuartz window.

The image builds one file at a time, so it fits in a 4 GB Docker VM. With more memory it
builds faster:

```bash
docker build --build-arg BUILD_JOBS=4 -t eagle-odometry .
```

### With ROS 2 Humble installed (Ubuntu 22.04)

```bash
rosdep update
rosdep install --from-paths eagle_perception/src --ignore-src -y
colcon build --cmake-args -DCMAKE_BUILD_TYPE=Release
source install/setup.bash
ros2 launch lidar_odometry odometry.launch.py bag:=/path/to/bag_folder
```

| Launch argument | Default                       | Meaning                                                                                        |
| --------------- | ----------------------------- | ---------------------------------------------------------------------------------------------- |
| `bag`           | empty                         | Bag folder to play. Empty: only the node starts, for a live sensor or your own `ros2 bag play` |
| `rate`          | `1.0`                         | Playback speed                                                                                 |
| `rviz`          | `true`                        | Open RViz with [`rviz/odometry.rviz`](eagle_perception/src/lidar_odometry/rviz/odometry.rviz)  |
| `config`        | the installed `odometry.yaml` | Parameter file of the node                                                                     |
| `use_sim_time`  | `true`                        | Follow the bag's clock. Use `false` with a live sensor                                         |

Build in Release: a Debug build needs about 0.4–0.9 s per scan, so it only keeps up with
`rate:=0.05`. With less than 8 GB of memory, build with `MAKEFLAGS=-j1` in front of `colcon`: each compiler process needs about 1.5 GB.

### Pausing and stepping

The player runs in the background, so its keyboard keys don't reach it. Its services do:

```bash
ros2 service call /rosbag2_player/toggle_paused rosbag2_interfaces/srv/TogglePaused
```

```bash
ros2 service call /rosbag2_player/burst rosbag2_interfaces/srv/Burst "{num_messages: 1}"
```

With Docker, [`tools/bag_ctl.sh`](eagle_perception/src/lidar_odometry/tools/bag_ctl.sh) does the same from the Mac or Linux host:

```bash
EAGLE_CONTAINER=eagle-odometry eagle_perception/src/lidar_odometry/tools/bag_ctl.sh pause
```

Its other commands are `resume`, `next N`, `rate R` and `where`.

## Run other bags

Any ROS 2 bag works if it has:

- **The bag folder:** the one with `metadata.yaml` and the `.db3` or `.mcap` file. Unzip it first if it comes as a `.zip`. If `metadata.yaml` is missing, `ros2 bag reindex -s sqlite3 FOLDER` (or `-s mcap`) rebuilds it.
- **Point clouds:** `sensor_msgs/PointCloud2` on `/lidar/points`.
- **A static TF:** on `/tf_static`, from `base_link` to the frame of the clouds. The node uses it to move the scans to the car, and skips any scan that arrives before it.
- **A car on mostly flat ground:** only x, y and yaw are estimated, and the ground plane levels each scan.

For a bag with another topic, other frames or another sensor:

1. Copy [`config/odometry.yaml`](eagle_perception/src/lidar_odometry/config/odometry.yaml) and edit it.
   - `input_topic`, `base_frame` and `odom_frame` are the names.
   - `crop.min_range` and `crop.max_range` should fit the sensor and the car body.
   - `ground.*` describes where the ground is in `base_link`.
2. Run it with the copy: `./run.sh BAG --config my.yaml`, or `config:=my.yaml` with `ros2 launch`.

The player gives `/lidar/points` a queue of 100 scans
([`config/bag_qos.yaml`](eagle_perception/src/lidar_odometry/config/bag_qos.yaml)). For another
topic name, add it to that file too. With Docker, then run `./run.sh BAG --build`.

## What it publishes

| Topic                             | Type                                        | What                                                                                   |
| --------------------------------- | ------------------------------------------- | -------------------------------------------------------------------------------------- |
| `/odometry`                       | `nav_msgs/Odometry`                         | Pose in `odom` and velocity in `base_link`, one per scan, stamped with the scan's time |
| TF `odom -> base_link`            | `tf2_msgs/TFMessage`                        | The same pose                                                                          |
| `/lidar_odometry/trajectory`      | `visualization_msgs/MarkerArray`            | Path so far, and an arrow at the current pose                                          |
| `/lidar_odometry/map`             | `sensor_msgs/PointCloud2`                   | The accumulated map in `odom`, every 10 scans (transient local)                        |
| `/lidar_odometry/filtered_points` | `sensor_msgs/PointCloud2`                   | The scan after cropping and ground removal, in `base_link`                             |
| `/lidar_odometry/processing_time` | `lidar_odometry_interfaces/ProcessingStats` | Milliseconds per stage, for every scan                                                 |

All names are parameters in `odometry.yaml`.

## How it works

#### Ingest

We subscribe to `/lidar/points` with a reliable QoS and a queue deep enough never to drop a scan. As the README warns, each message is about 35000 points, so it has to be split into many network fragments: with best effort, losing one fragment loses the whole scan without any error.

The queue can only absorb short spikes. If processing takes more than 100 ms on average, any queue fills up and the oldest scans get dropped. `checkForMissedScans` compares consecutive timestamps and warns when the gap exceeds `max_scan_gap_s`.

The static transform from `lidar` to `base_link` is looked up once, at the first scan, and cached. Each message is then converted to a PCL cloud keeping only `x`, `y` and `z`, since intensity and ring are not needed for odometry, and NaN points are removed, as a single NaN would corrupt the whole registration. The scan's timestamp is kept and used for everything we publish.

#### Crop

Only points whose distance from the sensor lies between `crop.min_range` and `crop.max_range` are kept. No square root is computed: for efficiency we compare only the squared distances. The crop is done in the sensor frame, where the range is exactly what the LiDAR measured.

A minimum range is needed because we get returns from the car's own body. They move rigidly with the sensor, so they look the same in every scan and tell the scan matcher that the car is not moving.

The maximum range is kept generous on purpose. A yaw error δθ moves a point at distance r by r·δθ, so distant buildings are the best constraint on yaw, and on straights they are often the only structures not parallel to the track.

#### Ground

We have to remove the ground from the cloud, and we do so in three steps.

First we apply the cached static transform, so the ground lies near `z = 0`, because `base_link` is on the ground at the centre of the rear axle. The sensor is mounted off-centre and not level, so before this transform the ground would be a tilted plane at the height of the sensor.

Then we fit the ground plane with RANSAC. The candidates are only the points with |z| below `ground.band` and closer than `ground.fit_radius`, where the scan is dense and walls far away cannot pull the plane. The model only accepts planes whose normal is within `ground.max_tilt_deg` of the vertical, so a wall can never be taken for the ground, and a plane with fewer than `ground.min_inliers` inliers is rejected.

Finally we use the plane to level the scan: the smallest rotation that brings its normal onto +z, followed by a shift that puts the ground exactly at `z = 0`. This removes the pitch and roll of the suspension under braking and in corners. At 50 m a tilt of only 1° moves a point by almost 0.9 m vertically, so without levelling the scans would not line up. After levelling, z, roll and pitch are known, and the scan matcher only has to estimate x, y and yaw. Every point below `ground.clearance` is then dropped.

Removing the ground matters for two reasons. A flat ground has vertical normals, so it adds nothing to x, y and yaw while being most of the points. Worse, the ground rings of a spinning LiDAR are circles at fixed distances from the sensor: they move with the car and, like the car body, pull the estimate towards zero motion.

#### Downsample

The cloud is voxel-filtered twice. A coarse cloud (`downsample.scan_voxel_size`, 0.5 m) keeps registration fast with about 2000 points, and a finer cloud (`downsample.map_voxel_size`, 0.2 m) goes into the map, so the map stays denser than any single scan and every scan point finds a close neighbour in it.

The voxel grid also evens out the density. The point density of a spinning LiDAR falls with the square of the distance, so in a raw scan the points close to the car would dominate the registration. After the voxel grid every region of space weighs about the same, and distant structures get the weight they deserve.

#### Predict

ICP only converges from a nearby starting point, and a car at 10 m/s moves a full metre between scans. So the starting guess repeats the last motion:

```
T_pred = T[k-1] · (T[k-2]⁻¹ · T[k-1])
```

The motion is expressed in the car's frame, so a turn is predicted as well. The guess is only wrong by the change of velocity over one scan, a·Δt²: even braking at 1 g that is about 10 cm, well within the reach of the scan matcher. The car starts from standstill at the origin, so both the first pose and the first motion are the identity.

#### Register

Starting from `T_pred`, we refine the pose with point-to-plane ICP solved by Gauss-Newton, repeating these steps until the update is tiny or `registration.max_iterations` is reached:

1. Transform each coarse scan point: `p' = R(θ)·p + t`.
2. Find its nearest map point `q`, and drop the pair if the distance exceeds `registration.max_correspondence_distance`.
3. Take the surface normal `n` at `q`, from a plane fitted to the neighbouring map points.
4. Compute the residual and its derivative with respect to (x, y, θ):

```
r = n · (p' − q)
J = [ n_x,  n_y,  n_y·(p'_x − t_x) − n_x·(p'_y − t_y) ]
```

5. Solve the weighted 3×3 system and add `δ` to the pose:

```
(Σ w·JᵀJ) δ = −Σ w·Jᵀ·r
```

The weight `w = 1 / (1 + (r/k)²)` is a Cauchy kernel: it shrinks for large residuals, so wrong pairs count less without a hard cut.

We use point-to-plane rather than point-to-point because two scans sample the same wall at different spots. Point-to-point would treat that offset as an error, while point-to-plane only penalises the distance perpendicular to the surface and lets points slide along it, converging in a few iterations.

If fewer than `registration.min_correspondences` pairs are found, the result is not trusted and the prediction is kept. The speed of the car comes from dividing the last motion by the time between the two scans.

#### Update the map

The map is a voxel hash map in the `odom` frame: each voxel of `local_map.voxel_size` (1 m) holds at most `local_map.max_points_per_voxel` points. The fine cloud is moved into `odom` with the new pose, and each point goes into its voxel only if the voxel is not full. To find the nearest neighbour we only look at the 27 voxels around the query, which is why a voxel must be at least as large as the correspondence distance.

Old voxels never expire. The track is small, so at the end of the lap the car re-registers against the geometry it saw at the start, when the drift was almost zero, and this acts as an implicit loop closure. It corrects the current pose but not the past ones, since there is no pose graph to spread the correction back along the trajectory.

#### Publish

Everything is stamped with the time of the scan, not the time the computation ended. We publish:

- the `nav_msgs/Odometry` on `/odometry` from `odom` to `base_link`, with the speed and yaw rate in the twist, and the same pose on TF;
- the trajectory as a `MarkerArray`: a line with every pose so far and an arrow showing where the car is heading;
- the filtered scan, to check the preprocessing;
- the accumulated map cloud, every `map_publish_every_n_scans` scans since it grows to tens of thousands of points, which covers the nice-to-have of path B;
- a `ProcessingTime` message for every scan, with the time spent in each stage and in total.

## Results on perception_bag

The bag has 344 scans at 10 Hz (34.3 s, about 35k points each).

Main points:

- **Every scan registered:** 344 of 344
- **Path:** a 213 m loop at up to 7 m/s. The car ends at x 19.42 m, y 4.35 m, yaw 15.0°, back on the straight it started on.
- **Map:** sharp. Each scan lands a median 3 mm from the 10 scans before it.
- **Time per scan:** median 25 ms, 95th percentile 39 ms. Release build, in Docker on an 8-core M1 Macbook Air.

## Troubleshooting

The map smears or the estimate flies off, with `Possibile scan perso` warnings. Scans are being lost, and after a gap the prediction starts too far away for ICP. Happened few times on my Macbook Air M1 and the common causes were:

- **A Debug build at full speed:** build in Release, or play at `rate:=0.05`.
- **A bag read from a slow disk** (an external drive, or Docker Desktop's file sharing on macOS): the player stalls at the start, then sends a burst bigger than the node's input queue. `run.sh` copies the bag into the container on macOS for this reason. Natively, put the bag on a local disk.

**No RViz window on macOS.** Check the XQuartz setting above, then quit XQuartz with Cmd-Q and run again.

**`c++: fatal error: Killed signal` during the build.** Docker ran out of memory: give it more, or keep `BUILD_JOBS=1`.

## Development on macOS with CLion

These scripts are for working on the code. They are not needed to run it.

Build the development image (ROS 2, build tools, Xephyr, no code) and the GUI container they use. The project is mounted at the same path inside it:

```bash
docker build --target dev -t ros-humble-dev .
```

```bash
docker create --name eagle-gui -e DISPLAY=host.docker.internal:0 -e LIBGL_ALWAYS_SOFTWARE=1 -v "$PWD:$PWD" -v "/path/to/your/bags:/data/bags:ro" ros-humble-dev sleep infinity
```

In CLion, add a Docker toolchain with the `ros-humble-dev` image. The node needs the message
package built into `install/` first:

```bash
docker run --rm -v "$PWD:$PWD" -w "$PWD" ros-humble-dev bash -c "source /opt/ros/humble/setup.bash && colcon build --packages-select lidar_odometry_interfaces"
```

Then, from [`eagle_perception/src/lidar_odometry/tools`](eagle_perception/src/lidar_odometry/tools):

| Script                        | What                                                                                                                                                            |
| ----------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `rviz.sh`                     | Opens RViz from `eagle-gui` in an XQuartz window, through Xephyr                                                                                                |
| `play_bag.sh [BAG]`           | Plays a bag from the bags folder, or any bag folder inside the project, into the node in CLion. `--list`, `--rate R`, `--from S`, `--paused`, `--wait-for-node` |
| `play_bag.sh --record NAME`   | Also records everything the node publishes into `recordings/NAME`                                                                                               |
| `play_bag.sh recordings/NAME` | Replays a recording without the node (stop it first)                                                                                                            |
| `bag_ctl.sh`                  | `pause`, `resume`, `next N`, `rate R`, `where`, and in a recording `back S`, `forward S`, `seek S`                                                              |

## AI Usage

| Tool              | What it was used for                                                                                                      |
| ----------------- | ------------------------------------------------------------------------------------------------------------------------- |
| Claude Opus 5.5   | Generated all the util functions and used to rewrite and improve performance on all the written LIDAR pipeline functions. |
| Claude Sonnet 5.5 | Generated the README markdown structure, formatting doc and grammar rewrite. Created the RViz window scheme.              |
