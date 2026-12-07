# Contributing

Thanks for wanting to contribute to this repo! This guide covers the layout of the repo and how to work on each part.

## Repo structure

```
simulations/
├── ros/             # ROS 2 workspace - Gazebo simulation packages
├── cli/             # Gazebo Python CLI (the `sim` command)
│   ├── cli.py       # Main entry point and argument parsing
│   ├── drpc.py      # Discord RPC integration
│   ├── paths.py     # Workspace path utilities
│   ├── output.py    # Terminal output helpers (info, warn, die)
│   └── gazebo/      # `sim <target>` / `sim clean` subcommands
├── docker/          # Gazebo Dockerfile and Compose configuration
├── pixi.toml        # Native environment definition (ROS 2 Jazzy + Gazebo Harmonic)
├── assets/          # Club branding
├── robots.json      # Gazebo runtime target registry
└── pyproject.toml   # Python package config
```

## Projects

### `ros/` - Gazebo Simulation

The ROS 2 workspace containing the Gazebo Harmonic simulation packages. Built with `colcon` via the native pixi environment or the Dev Container.

**Packages:**

- `<robot>_bringup` - launch files, controller YAML, RViz config
- `<robot>_description` - URDF/SDF models and meshes
- `sim_common` - shared ROS utilities and the joint GUI node
- `sim_worlds` - Gazebo world definitions

When adding or modifying a package, keep `package.xml` and `CMakeLists.txt` up to date so `colcon` can resolve build order and dependencies.

### `cli/` - Simulation CLI

Python package providing the root `sim` command for Gazebo:

**`sim <target>`** - Gazebo/ROS 2 simulation:

- `cli/gazebo/launch.py` - Gazebo build, environment, and launch orchestration
- `cli/gazebo/registry.py` - Runtime target registry loader

**Shared:**

- `cli/paths.py` - Workspace path utilities
- `cli/output.py` - Terminal output helpers (`info`, `warn`, `die`)

### `docs/` - Documentation site

Go look at the [trickfire-docs documentation](https://docs.trickfirerobotics.com/trickfire-docs/) for more info.

## Dev setup

The primary workflow uses pixi for a self-contained native environment. Follow the [Getting Started](https://docs.trickfirerobotics.com/gazebo-simulations/setup/getting-started/) guide.

For `docs/` changes, only Node.js is required.

After installing, run `make hooks` once to register the git pre-commit and commit-msg hooks locally.

## Formatting

All formatters run automatically on save in VS Code. Install the recommended extensions when prompted.

| Language               | Formatter                                                                                                         |
| ---------------------- | ----------------------------------------------------------------------------------------------------------------- |
| Python                 | [Ruff](https://docs.astral.sh/ruff/) (`charliermarsh.ruff`)                                                       |
| JS / TS / JSON / JSONC | Prettier (`esbenp.prettier-vscode`) - follow the project's Prettier configuration (including 4-space indentation) |
| XML                    | XML Tools (`DotJoshJohnson.xml`)                                                                                  |
| Dockerfile             | Docker (`ms-azuretools.vscode-containers`)                                                                        |
