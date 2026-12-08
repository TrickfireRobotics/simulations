<img src="assets/mini-logo.png" align="right" width="90" alt="TrickFire Robotics">

# Simulations

Rover simulation environments for TrickFire Robotics.

This project runs [**Gazebo Harmonic**](https://gazebosim.org/docs/harmonic/install/) with [ROS 2 Jazzy](https://docs.ros.org/en/jazzy/index.html) for robot subsystems and joint control.

## Highlights

- **Viator** - our complete rover model with its arm, drivebase, cameras, and GNSS
- **Marsyard terrain** - a heightmap of the European Rover Challenge terrain, for realistic Mars-like drive and arm testing

<img src="assets/screenshots/viator.png" width="100%" alt="Gazebo Rover screenshot">
<img src="assets/screenshots/viator-rviz.png" width="100%" alt="Gazebo RViz screenshot">

## Documentation

**Full documentation is at [docs.trickfirerobotics.com/simulations](https://docs.trickfirerobotics.com/simulations)**

- [Getting Started](https://docs.trickfirerobotics.com/simulations) - native setup, Dev Container alternative, first launch
- [Running Gazebo](https://docs.trickfirerobotics.com/simulations/gazebo/gazebo) - targets, features, and launch settings
- [Dev Notes](https://docs.trickfirerobotics.com/simulations/dev-notes) - architecture decisions, Docker environment internals, CLI tips

## Credits

Some simulation assets are vendored from outside sources:

- **Marsyard terrain** - from [Mars Society Polska](https://marssociety.pl/), vendored via [LeoRover/leo_simulator-ros2](https://github.com/LeoRover/leo_simulator-ros2) under the MIT license
- **Walking person model** - by Marina Kollmitz, created with [MakeHuman](http://www.makehuman.org/)
- **Hammer model** - by Nate Koenig / Open Source Robotics Foundation
- **Space skybox starfield** - built from NASA/Goddard Space Flight Center's [Deep Star Maps 2020](https://svs.gsfc.nasa.gov/4851/) (Gaia DR2 data: ESA/Gaia/DPAC)
- **Astronaut model** - from [Sketchfab](https://skfb.ly/oVwuz) by Antropik, licensed under [Creative Commons Attribution](http://creativecommons.org/licenses/by/4.0/).
- **Spart Weight model** - from [Sketchfab](https://skfb.ly/oJYxZ) by Sahil_3D, licensed under [Creative Commons Attribution](http://creativecommons.org/licenses/by/4.0/).

See each model's directory under `ros/sim_worlds/models/` for full attribution and license details. Thank you to each one of these sources for providing these assets!
