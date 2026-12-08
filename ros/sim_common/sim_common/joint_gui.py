#!/usr/bin/env python3
"""
GUI for posting joint trajectory updates to ROS2 arm model.
Dynamically discovers joints from /joint_states and trajectory topics
via get_topic_names_and_types().
"""

import sys
import threading
import tkinter as tk
import xml.etree.ElementTree as et
from tkinter import ttk

import rclpy
import xacro
from builtin_interfaces.msg import Duration
from rclpy.node import Node
from sensor_msgs.msg import JointState
from trajectory_msgs.msg import JointTrajectory, JointTrajectoryPoint

# CONFIG
JOINT_MIN = -3.14
JOINT_MAX = 3.14
DEFAULT_DURATION = 2.0
DISCOVERY_TIMEOUT_S = 30.0  # seconds to wait for /joint_states
DEFAULT_JOG_SPEED = 0.5  # rad/s
JOG_TICK_MS = 50


class JointPublisher(Node):
    """Main class"""

    def __init__(self, urdf_file_name: str) -> None:
        super().__init__("joint_gui")
        self.possible_joints = self._parse_urdf_joints(urdf_file_name)

        self.joint_names: list[str] = []
        self.current_positions: dict[str, float] = {}
        self._joints_ready = threading.Event()
        self.joint_publishers: dict[str, rclpy.publisher.Publisher] = {}

        self._joint_state_sub = self.create_subscription(
            JointState, "/joint_states", self._on_joint_states, 10
        )

    def _parse_urdf_joints(self, urdf_file_name: str) -> dict[str, dict]:
        """Reads through the urdf, gets all revolute and continuous joints, parses
        the max and min angles (continuous joints have none) and returns them in
        the form of a dictionary.

        A combined robot description (e.g. a rover with wheels alongside an arm)
        can define continuous joints driven by a velocity interface - those belong
        to a different controller/topic entirely and would make the arm's
        trajectory controller reject any message this GUI sends. Restrict to
        joints with a position command_interface in <ros2_control>, when present."""

        doc = xacro.process_file(urdf_file_name)
        root = et.fromstring(doc.toxml())

        position_joints = {
            joint.get("name")
            for ros2_control in root.iter("ros2_control")
            for joint in ros2_control.findall("joint")
            if joint.find("command_interface[@name='position']") is not None
        }

        joints = {}
        for joint in root.iter("joint"):
            joint_type = joint.get("type")
            if joint_type not in ("revolute", "continuous"):
                continue
            name = joint.get("name")
            if name is None:
                continue
            if position_joints and name not in position_joints:
                continue

            is_continuous = joint_type == "continuous"
            limit = joint.find("limit")
            if is_continuous or limit is None:
                min_angle = None
                max_angle = None
            else:
                min_angle = float(limit.get("lower", JOINT_MIN))
                max_angle = float(limit.get("upper", JOINT_MAX))

            # initially origin angle will be 0, when a joint is discovered update value
            joints[name] = {
                "min": min_angle,
                "max": max_angle,
                "origin": 0.0,
                "continuous": is_continuous,
            }
        return joints

    def _on_joint_states(self, msg: JointState) -> None:
        """
        Callback for /joint_states.
        Captures joint names on the first message and signals readiness.
        Continuously updates current_positions on every message.
        """
        if not self.joint_names and msg.name:
            # /joint_states may carry joints this GUI doesn't control (e.g. a
            # rover's continuous wheel joints alongside the arm's revolute
            # ones) - only track the ones we actually parsed sliders for.
            discovered = [name for name in msg.name if name in self.possible_joints]
            if discovered:
                self.joint_names = discovered
                self.get_logger().info(f"Discovered joints: {self.joint_names}")
                self._joints_ready.set()
                # find origin angle and then update accordingly
                for name, position in zip(msg.name, msg.position):
                    if name in self.possible_joints:
                        self.possible_joints[name]["origin"] = position

        # Always track latest positions
        for name, position in zip(msg.name, msg.position):
            self.current_positions[name] = position

    def wait_for_joints(self, timeout: float = DISCOVERY_TIMEOUT_S) -> bool:
        """
        Block until joint names have been discovered or the timeout expires.
        Returns True if joints were found.
        """
        return self._joints_ready.wait(timeout=timeout)

    def discover_trajectory_topics(self) -> list[str]:
        """Return all currently advertised topics that carry JointTrajectory messages"""
        return [
            topic
            for topic, types in self.get_topic_names_and_types()
            if "trajectory_msgs/msg/JointTrajectory" in types
        ]

    def publish(
        self,
        topic: str,
        joint_names: list[str],
        positions: list[float],
        duration: float = DEFAULT_DURATION,
    ) -> None:
        """
        Build and publish a JointTrajectory message to the given topic.
        Creates the publisher lazily on first use.
        """
        if topic not in self.joint_publishers:
            self.joint_publishers[topic] = self.create_publisher(JointTrajectory, topic, 10)

        sec = int(duration)
        nanosec = int((duration - sec) * 1e9)

        msg = JointTrajectory()
        msg.joint_names = joint_names
        point = JointTrajectoryPoint()
        point.positions = [float(p) for p in positions]
        point.time_from_start = Duration(sec=sec, nanosec=nanosec)
        msg.points = [point]

        self.joint_publishers[topic].publish(msg)
        self.get_logger().info(
            f"Published to {topic}: {dict(zip(joint_names, [f'{p:.3f}' for p in positions]))}"
        )


class JointGui:
    """Joint GUI class"""

    _POLL_MS = 100
    _MAX_POLLS = int(DISCOVERY_TIMEOUT_S * 1000 / _POLL_MS)

    def __init__(self, root: tk.Tk, node: JointPublisher) -> None:
        self.root = root
        self.node = node
        self.sliders: dict[str, tk.DoubleVar] = {}
        self.value_labels: dict[str, tk.Label] = {}
        self.duration_var = tk.DoubleVar(value=DEFAULT_DURATION)
        self.status_var = tk.StringVar(value="Discovering joints from /joint_states…")
        self._topic_var = tk.StringVar()
        self._topics_combo: ttk.Combobox | None = None

        # Per-joint limit/continuous configuration
        self.continuous_vars: dict[str, tk.BooleanVar] = {}
        self.min_vars: dict[str, tk.StringVar] = {}
        self.max_vars: dict[str, tk.StringVar] = {}
        self.min_entries: dict[str, ttk.Entry] = {}
        self.max_entries: dict[str, ttk.Entry] = {}
        self.control_areas: dict[str, tk.Frame] = {}
        self.scales: dict[str, ttk.Scale] = {}

        # Jog state for continuous joints
        self.jog_speed_vars: dict[str, tk.DoubleVar] = {}
        self.jog_positions: dict[str, float] = {}
        self.jog_after_ids: dict[str, str] = {}

        root.title("Joint GUI")
        root.minsize(620, 120)

        # Discovery / status label shown while waiting
        self._status_label = tk.Label(root, textvariable=self.status_var, fg="gray")
        self._status_label.pack(pady=16)

        # Frame that holds the real controls (hidden until joints are known)
        self._controls = tk.Frame(root)

        self.root.after(self._POLL_MS, self._poll_discovery)

    # ------------------------------------------------------------------
    # Discovery
    # ------------------------------------------------------------------

    def _poll_discovery(self, attempt: int = 0) -> None:
        """
        Periodically check whether joint names have arrived.
        Builds the UI when ready or shows an error after timeout.
        """
        if self.node.joint_names:
            self._build_controls()
        elif attempt >= self._MAX_POLLS:
            self.status_var.set(
                f"No joints found after {DISCOVERY_TIMEOUT_S:.0f}s.\n"
                "Is /joint_states being published?"
            )
            self._status_label.config(fg="red")
        else:
            self.root.after(self._POLL_MS, lambda: self._poll_discovery(attempt + 1))

    def _refresh_topics(self) -> None:
        """Re-query available trajectory topics and update the combobox values"""
        topics = self.node.discover_trajectory_topics()
        if self._topics_combo is not None:
            self._topics_combo["values"] = topics
            if topics and self._topic_var.get() not in topics:
                self._topic_var.set(topics[0])
        self.status_var.set(f"Found {len(topics)} trajectory topic(s)")

    # ------------------------------------------------------------------
    # UI construction (called once joints are known)
    # ------------------------------------------------------------------

    def _build_controls(self) -> None:
        """
        Construct all UI controls (topic selector, joint sliders, duration spinbox, action buttons)
        once joints are known.
        """
        joints = self.node.joint_names
        topics = self.node.discover_trajectory_topics()
        self._topic_var.set(
            topics[0] if topics else "/joint_trajectory_controller/joint_trajectory"
        )

        # --- Topic row ---
        topic_frame = tk.Frame(self._controls, pady=4)
        topic_frame.pack(fill=tk.X, padx=16)
        tk.Label(topic_frame, text="Topic", width=14, anchor="w").pack(side=tk.LEFT)
        self._topics_combo = ttk.Combobox(
            topic_frame,
            textvariable=self._topic_var,
            values=topics,
            width=34,
        )
        self._topics_combo.pack(side=tk.LEFT, padx=6)
        ttk.Button(topic_frame, text="Refresh", command=self._refresh_topics).pack(
            side=tk.LEFT, padx=2
        )

        ttk.Separator(self._controls, orient=tk.HORIZONTAL).pack(fill=tk.X, padx=16, pady=6)

        # --- Joint rows ---
        for joint in joints:
            info = self.node.possible_joints[joint]
            frame = tk.Frame(self._controls, pady=3)
            frame.pack(fill=tk.X, padx=16)

            tk.Label(frame, text=joint, width=14, anchor="w").pack(side=tk.LEFT)

            min_var = tk.StringVar(
                value=f"{info['min']:.3f}" if info["min"] is not None else f"{JOINT_MIN:.3f}"
            )
            max_var = tk.StringVar(
                value=f"{info['max']:.3f}" if info["max"] is not None else f"{JOINT_MAX:.3f}"
            )
            self.min_vars[joint] = min_var
            self.max_vars[joint] = max_var

            min_entry = ttk.Entry(frame, textvariable=min_var, width=6)
            min_entry.pack(side=tk.LEFT, padx=(6, 2))
            min_entry.bind("<Return>", lambda e, j=joint: self._apply_limits(j))
            min_entry.bind("<FocusOut>", lambda e, j=joint: self._apply_limits(j))
            self.min_entries[joint] = min_entry

            control_area = tk.Frame(frame)
            control_area.pack(side=tk.LEFT, padx=4)
            self.control_areas[joint] = control_area

            max_entry = ttk.Entry(frame, textvariable=max_var, width=6)
            max_entry.pack(side=tk.LEFT, padx=(2, 6))
            max_entry.bind("<Return>", lambda e, j=joint: self._apply_limits(j))
            max_entry.bind("<FocusOut>", lambda e, j=joint: self._apply_limits(j))
            self.max_entries[joint] = max_entry

            lbl = tk.Label(frame, text=" 0.000", width=7, anchor="w")
            lbl.pack(side=tk.LEFT)
            self.value_labels[joint] = lbl

            cont_var = tk.BooleanVar(value=bool(info["continuous"]))
            self.continuous_vars[joint] = cont_var
            self.jog_speed_vars[joint] = tk.DoubleVar(value=DEFAULT_JOG_SPEED)
            ttk.Checkbutton(
                frame,
                text="Continuous",
                variable=cont_var,
                command=lambda j=joint: self._toggle_continuous(j),
            ).pack(side=tk.LEFT, padx=4)

            self._build_joint_control(joint)
            self._set_limit_entries_state(joint)

        ttk.Separator(self._controls, orient=tk.HORIZONTAL).pack(fill=tk.X, padx=16, pady=6)

        # --- Duration row ---
        dur_frame = tk.Frame(self._controls, pady=4)
        dur_frame.pack(fill=tk.X, padx=16)
        tk.Label(dur_frame, text="Duration (s)", width=14, anchor="w").pack(side=tk.LEFT)
        ttk.Spinbox(
            dur_frame,
            from_=0.1,
            to=10.0,
            increment=0.1,
            textvariable=self.duration_var,
            width=6,
        ).pack(side=tk.LEFT, padx=6)

        # --- Buttons ---
        btn_frame = tk.Frame(self._controls, pady=8)
        btn_frame.pack()
        ttk.Button(btn_frame, text="Send", command=self._send).pack(side=tk.LEFT, padx=4)
        ttk.Button(btn_frame, text="Sync", command=self._sync).pack(side=tk.LEFT, padx=4)
        ttk.Button(btn_frame, text="Reset", command=self._reset).pack(side=tk.LEFT, padx=4)

        # Swap discovery label for controls + move status label to bottom
        self._status_label.pack_forget()
        self._controls.pack(fill=tk.BOTH, expand=True)
        self.status_var.set(f"Ready - {len(joints)} joints on {len(topics)} topic(s)")
        tk.Label(self.root, textvariable=self.status_var, fg="gray").pack(pady=(0, 8))

    # ------------------------------------------------------------------
    # Per-joint control building (slider vs. jog)
    # ------------------------------------------------------------------

    def _build_joint_control(self, joint: str) -> None:
        """Populate a joint's control area with either a bounded slider or,
        for continuous joints, jog buttons - replacing whatever was there before"""
        area = self.control_areas[joint]
        for child in area.winfo_children():
            child.destroy()
        self.scales.pop(joint, None)

        if self.continuous_vars[joint].get():
            self._build_jog_control(joint, area)
        else:
            self._build_slider_control(joint, area)

    def _build_slider_control(self, joint: str, area: tk.Frame) -> None:
        """Build a bounded position slider using the joint's current min/max"""
        min_angle, max_angle = self._read_limits(joint)
        var = tk.DoubleVar(value=0.0)
        self.sliders[joint] = var
        scale = ttk.Scale(
            area,
            from_=min_angle,
            to=max_angle,
            orient=tk.HORIZONTAL,
            variable=var,
            length=220,
            command=lambda val, j=joint: self._on_slider(j, val),  # type: ignore[misc]
        )
        scale.pack(side=tk.LEFT)
        self.scales[joint] = scale

    def _build_jog_control(self, joint: str, area: tk.Frame) -> None:
        """Build jog buttons + speed spinbox for a continuous (spin forever) joint"""
        self.sliders.pop(joint, None)

        jog_left = ttk.Button(area, text="◀")
        jog_left.pack(side=tk.LEFT)
        jog_left.bind("<ButtonPress-1>", lambda e, j=joint: self._start_jog(j, -1))
        jog_left.bind("<ButtonRelease-1>", lambda e, j=joint: self._stop_jog(j))

        ttk.Spinbox(
            area,
            from_=0.05,
            to=5.0,
            increment=0.05,
            textvariable=self.jog_speed_vars[joint],
            width=5,
        ).pack(side=tk.LEFT, padx=4)
        tk.Label(area, text="rad/s").pack(side=tk.LEFT, padx=(0, 4))

        jog_right = ttk.Button(area, text="▶")
        jog_right.pack(side=tk.LEFT)
        jog_right.bind("<ButtonPress-1>", lambda e, j=joint: self._start_jog(j, 1))
        jog_right.bind("<ButtonRelease-1>", lambda e, j=joint: self._stop_jog(j))

    def _read_limits(self, joint: str) -> tuple[float, float]:
        """Parse the joint's min/max entry fields, falling back to the global
        defaults if they're empty or invalid"""
        try:
            min_angle = float(self.min_vars[joint].get())
        except ValueError:
            min_angle = JOINT_MIN
        try:
            max_angle = float(self.max_vars[joint].get())
        except ValueError:
            max_angle = JOINT_MAX
        if min_angle > max_angle:
            min_angle, max_angle = max_angle, min_angle
        return min_angle, max_angle

    def _set_limit_entries_state(self, joint: str) -> None:
        """Limits don't apply to continuous joints, so disable their entries while jogging"""
        state = "disabled" if self.continuous_vars[joint].get() else "normal"
        self.min_entries[joint].config(state=state)
        self.max_entries[joint].config(state=state)

    def _apply_limits(self, joint: str) -> None:
        """Push edited min/max entry values into the slider's range and the node's
        tracked limits, clamping the current slider value if it's now out of range"""
        if self.continuous_vars[joint].get():
            return
        min_angle, max_angle = self._read_limits(joint)
        self.min_vars[joint].set(f"{min_angle:.3f}")
        self.max_vars[joint].set(f"{max_angle:.3f}")
        self.node.possible_joints[joint]["min"] = min_angle
        self.node.possible_joints[joint]["max"] = max_angle

        scale = self.scales.get(joint)
        if scale is not None:
            scale.config(from_=min_angle, to=max_angle)
            var = self.sliders[joint]
            clamped = min(max(var.get(), min_angle), max_angle)
            if clamped != var.get():
                var.set(clamped)
                self.value_labels[joint].config(text=f"{clamped:+.3f}")

    def _toggle_continuous(self, joint: str) -> None:
        """Flip a joint between a bounded slider and continuous jog controls"""
        self._stop_jog(joint)
        self.node.possible_joints[joint]["continuous"] = self.continuous_vars[joint].get()
        self._set_limit_entries_state(joint)
        self._build_joint_control(joint)
        if not self.continuous_vars[joint].get():
            self._apply_limits(joint)

    # ------------------------------------------------------------------
    # Jogging (continuous joints)
    # ------------------------------------------------------------------

    def _start_jog(self, joint: str, direction: int) -> None:
        """Begin repeatedly nudging a continuous joint's position while a jog button is held"""
        if joint in self.jog_after_ids:
            return
        self.jog_positions.setdefault(
            joint, self.node.current_positions.get(joint, self.node.possible_joints[joint]["origin"])
        )
        self._jog_tick(joint, direction)

    def _jog_tick(self, joint: str, direction: int) -> None:
        """One jog step: advance the tracked position and publish it, then reschedule"""
        speed = self.jog_speed_vars[joint].get()
        dt = JOG_TICK_MS / 1000.0
        self.jog_positions[joint] += direction * speed * dt
        self.value_labels[joint].config(text=f"{self.jog_positions[joint]:+.3f}")

        topic = self._topic_var.get().strip()
        if topic:
            joints, positions = self._full_target_positions()
            self.node.publish(topic, joints, positions, duration=dt * 2)

        self.jog_after_ids[joint] = self.root.after(
            JOG_TICK_MS, lambda: self._jog_tick(joint, direction)
        )

    def _stop_jog(self, joint: str) -> None:
        """Stop jogging a joint, cancelling its scheduled position updates"""
        after_id = self.jog_after_ids.pop(joint, None)
        if after_id is not None:
            self.root.after_cancel(after_id)

    # ------------------------------------------------------------------
    # Callbacks
    # ------------------------------------------------------------------

    def _on_slider(self, joint: str, val: str) -> None:
        """Update the numeric label next to a slider whenever its value changes"""
        self.value_labels[joint].config(text=f"{float(val):+.3f}")

    def _full_target_positions(self) -> tuple[list[str], list[float]]:
        """Build the complete joint_names/positions pair for every discovered joint.

        joint_trajectory_controller rejects a trajectory unless it names every
        joint it controls, so any publish - a full Send or a single-joint jog
        step - has to include all of them, not just the one being changed."""
        joints = list(self.node.joint_names)
        positions = []
        for j in joints:
            if j in self.sliders:
                positions.append(self.sliders[j].get() + self.node.possible_joints[j]["origin"])
            else:
                positions.append(
                    self.jog_positions.get(
                        j,
                        self.node.current_positions.get(
                            j, self.node.possible_joints[j]["origin"]
                        ),
                    )
                )
        return joints, positions

    def _send(self) -> None:
        """Read current slider/jog positions and publish a full trajectory command"""
        topic = self._topic_var.get().strip()
        if not topic:
            self.status_var.set("No topic selected")
            return
        joints, positions = self._full_target_positions()
        self.node.publish(topic, joints, positions, self.duration_var.get())
        self.status_var.set(f"Sent to {topic}: {[f'{p:.2f}' for p in positions]}")

    def _sync(self) -> None:
        """Sync sliders to the current joint positions reported by /joint_states,
        and resync jog joints' tracked position so jogging resumes from reality"""
        current = self.node.current_positions
        if not current:
            self.status_var.set("No joint state data available")
            return
        for joint in self.node.joint_names:
            if joint not in current:
                continue
            if joint in self.sliders:
                offset = current[joint] - self.node.possible_joints[joint]["origin"]
                self.sliders[joint].set(offset)
                self.value_labels[joint].config(text=f"{offset:+.3f}")
            else:
                self.jog_positions[joint] = current[joint]
                self.value_labels[joint].config(text=f"{current[joint]:+.3f}")
        self.status_var.set("Synced to current joint positions")

    def _reset(self) -> None:
        """Zero all bounded joint sliders and reset tracked jog positions to origin"""
        for joint in self.node.joint_names:
            if joint in self.sliders:
                self.sliders[joint].set(0.0)
                self.value_labels[joint].config(text="0.0")
            else:
                self.jog_positions[joint] = self.node.possible_joints[joint]["origin"]
                self.value_labels[joint].config(text="0.0")
        self.status_var.set("Reset")


def main() -> None:
    """Take in the filename,
    Initialise ROS2, spin the node on a background thread, then run the Tkinter event loop"""
    if len(sys.argv) < 2:
        print("Failed no path was provided")
        sys.exit(1)

    filepath = sys.argv[1]
    rclpy.init()
    node = JointPublisher(filepath)

    spin_thread = threading.Thread(target=rclpy.spin, args=(node,), daemon=True)
    spin_thread.start()

    root = tk.Tk()
    JointGui(root, node)

    try:
        root.mainloop()
    finally:
        node.destroy_node()
        rclpy.shutdown()


def build_with_filepath(urdf_filepath: str) -> None:
    """Same as main but this is just a method to build with the urdf path in launch scripts"""
    rclpy.init()
    node = JointPublisher(urdf_filepath)

    spin_thread = threading.Thread(target=rclpy.spin, args=(node,), daemon=True)
    spin_thread.start()

    root = tk.Tk()
    JointGui(root, node)

    try:
        root.mainloop()
    finally:
        node.destroy_node()
        rclpy.shutdown()


if __name__ == "__main__":
    main()
