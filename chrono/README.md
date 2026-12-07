# Chrono terrain simulation

This directory is a self-contained C++/Docker subproject for TrickFire's Project Chrono SCM
terrain simulation. It does not use the repository's ROS/Gazebo image or Python CLI.

Open this directory in VS Code and choose **Reopen in Container**, then use:

```bash
make run
make run WHEEL=wheel-1
make wheels
make clean
```

The dependency image contains Project Chrono and VulkanSceneGraph. The local development image
only adds a non-root user and C++ tooling, so rebuilding it is quick.
