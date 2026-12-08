#!/usr/bin/env python3
"""
usage: scripts/glb_to_model.py <model.glb> [--name NAME] [--scale SCALE] [--force]
"""

import argparse
import itertools
import json
import re
import shutil
import struct
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
MODELS_DIR = REPO_ROOT / "ros" / "sim_worlds" / "models"

MODEL_CONFIG_TEMPLATE = """<?xml version="1.0"?>
<model>
    <name>{name}</name>
    <version>1.0</version>
    <sdf version="1.6">model.sdf</sdf>

    <author>
        <name>Trickfire Robotics</name>
        <email>tfrbtcs@uw.edu</email>
    </author>

    <description>
    {name}. {size_x:.3g} x {size_y:.3g} x {size_z:.3g} m (X x Y x Z), generated from {glb_name}.
    </description>
</model>
"""

MODEL_SDF_TEMPLATE = """<?xml version="1.0" ?>
<sdf version="1.6">
    <model name="{name}">
        <static>true</static>
        <link name="link">
            <!-- Bounding box of the mesh ({size_x:.3g} x {size_y:.3g} x {size_z:.3g} m), origin at the base centre -->
            <collision name="collision">
                <pose>0 0 {half_height:.4g} 0 0 0</pose>
                <geometry>
                    <box>
                        <size>{size_x:.4g} {size_y:.4g} {size_z:.4g}</size>
                    </box>
                </geometry>
            </collision>

            <!-- Recentres the mesh (its raw coordinates aren't necessarily centred on the
            object's own origin); check orientation in the sim and add a roll/pitch/yaw
            here if the mesh is flipped -->
            <visual name="visual">
                <pose>{offset_x:.6g} {offset_y:.6g} {offset_z:.6g} 0 0 0</pose>
                <geometry>
                    <mesh>
                        <uri>model://{name}/meshes/{name}.glb</uri>
                        <scale>{scale:.6g} {scale:.6g} {scale:.6g}</scale>
                    </mesh>
                </geometry>
            </visual>
        </link>
    </model>
</sdf>
"""


def identity():
    return [[1.0, 0.0, 0.0, 0.0], [0.0, 1.0, 0.0, 0.0], [0.0, 0.0, 1.0, 0.0], [0.0, 0.0, 0.0, 1.0]]


def mat_mul(a, b):
    return [[sum(a[i][k] * b[k][j] for k in range(4)) for j in range(4)] for i in range(4)]


def translation_matrix(t):
    m = identity()
    m[0][3], m[1][3], m[2][3] = t
    return m


def scale_matrix(s):
    m = identity()
    m[0][0], m[1][1], m[2][2] = s
    return m


def quat_to_matrix(q):
    x, y, z, w = q
    m = identity()
    m[0][0] = 1 - 2 * (y * y + z * z)
    m[0][1] = 2 * (x * y - z * w)
    m[0][2] = 2 * (x * z + y * w)
    m[1][0] = 2 * (x * y + z * w)
    m[1][1] = 1 - 2 * (x * x + z * z)
    m[1][2] = 2 * (y * z - x * w)
    m[2][0] = 2 * (x * z - y * w)
    m[2][1] = 2 * (y * z + x * w)
    m[2][2] = 1 - 2 * (x * x + y * y)
    return m


def node_local_matrix(node):
    if "matrix" in node:
        flat = node["matrix"]
        return [[flat[c * 4 + r] for c in range(4)] for r in range(4)]
    t = node.get("translation", [0.0, 0.0, 0.0])
    r = node.get("rotation", [0.0, 0.0, 0.0, 1.0])
    s = node.get("scale", [1.0, 1.0, 1.0])
    return mat_mul(mat_mul(translation_matrix(t), quat_to_matrix(r)), scale_matrix(s))


def transform_point(m, p):
    x, y, z = p
    out = [sum(m[i][j] * v for j, v in enumerate((x, y, z, 1.0))) for i in range(4)]
    return out[0], out[1], out[2]


def load_gltf_json(glb_path):
    with open(glb_path, "rb") as f:
        magic, _version, _length = struct.unpack("<4sII", f.read(12))
        if magic != b"glTF":
            raise ValueError(f"{glb_path} is not a binary glTF (.glb) file")
        chunk_length, chunk_type = struct.unpack("<II", f.read(8))
        if chunk_type != 0x4E4F534A:  # "JSON"
            raise ValueError(f"{glb_path} does not start with a JSON chunk")
        return json.loads(f.read(chunk_length))


def compute_world_bounds(gltf):
    bounds_min = [float("inf")] * 3
    bounds_max = [float("-inf")] * 3

    def visit(node_idx, parent_world):
        node = gltf["nodes"][node_idx]
        world = mat_mul(parent_world, node_local_matrix(node))
        if "mesh" in node:
            for prim in gltf["meshes"][node["mesh"]]["primitives"]:
                pos_idx = prim.get("attributes", {}).get("POSITION")
                if pos_idx is None:
                    continue
                accessor = gltf["accessors"][pos_idx]
                if "min" not in accessor or "max" not in accessor:
                    raise ValueError(
                        "a POSITION accessor has no min/max bounds; "
                        "re-export the glb with bounds included"
                    )
                for corner in itertools.product(*zip(accessor["min"], accessor["max"])):
                    wx, wy, wz = transform_point(world, corner)
                    for axis, value in enumerate((wx, wy, wz)):
                        bounds_min[axis] = min(bounds_min[axis], value)
                        bounds_max[axis] = max(bounds_max[axis], value)
        for child in node.get("children", []):
            visit(child, world)

    scene = gltf["scenes"][gltf.get("scene", 0)]
    for root in scene.get("nodes", []):
        visit(root, identity())

    if bounds_min[0] == float("inf"):
        raise ValueError("no mesh geometry found in the glb's default scene")

    return bounds_min, bounds_max


def default_name(glb_path):
    stem = glb_path.stem.lower()
    return re.sub(r"[^a-z0-9]+", "_", stem).strip("_")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("glb_path", type=Path, help="path to the source .glb file")
    parser.add_argument("--name", help="model name (default: derived from the glb filename)")
    parser.add_argument(
        "--scale",
        type=float,
        default=1.0,
        help="uniform scale factor, for meshes not authored in metres (e.g. 0.001 for mm)",
    )
    parser.add_argument("--force", action="store_true", help="overwrite an existing model dir")
    args = parser.parse_args()

    if not args.glb_path.is_file():
        sys.exit(f"error: {args.glb_path} does not exist")

    name = args.name or default_name(args.glb_path)
    model_dir = MODELS_DIR / name
    if model_dir.exists() and not args.force:
        sys.exit(f"error: {model_dir} already exists (use --force to overwrite)")

    gltf = load_gltf_json(args.glb_path)
    bounds_min, bounds_max = compute_world_bounds(gltf)
    size = [(bounds_max[i] - bounds_min[i]) * args.scale for i in range(3)]
    center = [(bounds_min[i] + bounds_max[i]) / 2 for i in range(3)]
    offset = [-center[0] * args.scale, -center[1] * args.scale, -bounds_min[2] * args.scale]

    meshes_dir = model_dir / "meshes"
    meshes_dir.mkdir(parents=True, exist_ok=True)
    dest_glb = meshes_dir / f"{name}.glb"
    if dest_glb.resolve() != args.glb_path.resolve():
        shutil.copy2(args.glb_path, dest_glb)

    (model_dir / "model.config").write_text(
        MODEL_CONFIG_TEMPLATE.format(
            name=name, glb_name=args.glb_path.name, size_x=size[0], size_y=size[1], size_z=size[2]
        )
    )
    (model_dir / "model.sdf").write_text(
        MODEL_SDF_TEMPLATE.format(
            name=name,
            size_x=size[0],
            size_y=size[1],
            size_z=size[2],
            half_height=size[2] / 2,
            offset_x=offset[0],
            offset_y=offset[1],
            offset_z=offset[2],
            scale=args.scale,
        )
    )

    print(f"created {model_dir}")
    print(f"bounding box: {size[0]:.3g} x {size[1]:.3g} x {size[2]:.3g} m (X x Y x Z)")


if __name__ == "__main__":
    main()
