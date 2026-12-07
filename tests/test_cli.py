import unittest
from unittest.mock import patch

from cli.cli import build_parser
from cli.gazebo.cli import _resolve_options
from cli.gazebo.registry import load_robots_json


class GazeboCliTests(unittest.TestCase):
    def setUp(self) -> None:
        self.parser = build_parser()
        self.targets = {target["name"]: target for target in load_robots_json()}

    def test_target_features_resolve_to_launch_options(self) -> None:
        controller_ui, launch_args = _resolve_options(
            self.targets["viator"],
            ["keyboard", "ttt", "free-camera"],
            ["zed_frame_rate=30"],
        )

        self.assertTrue(controller_ui)
        self.assertEqual(
            launch_args,
            ["ttt:=true", "follow_rover:=false", "zed_frame_rate:=30"],
        )

    def test_launch_keeps_rpc_and_maps_build_mode(self) -> None:
        args = self.parser.parse_args(["gazebo", "arm", "joints", "--build", "reuse"])

        with patch("cli.gazebo.cli.threading.Thread") as thread:
            with patch("cli.gazebo.cli.build_and_launch") as build_and_launch:
                with patch("cli.gazebo.cli.in_pixi", return_value=False):
                    args.handler(args)

        thread.assert_called_once()
        thread.return_value.start.assert_called_once()
        self.assertEqual(thread.call_args.kwargs["kwargs"]["robot_name"], "arm")
        build_and_launch.assert_called_once_with(
            "arm",
            build_only=False,
            no_build=True,
            controller_gui=False,
            launch_args=["joint_gui:=true"],
        )

    def test_invalid_launch_setting_is_rejected(self) -> None:
        with self.assertRaisesRegex(ValueError, "Expected --set NAME=VALUE"):
            _resolve_options(self.targets["arm"], [], ["not-a-setting"])


if __name__ == "__main__":
    unittest.main()
