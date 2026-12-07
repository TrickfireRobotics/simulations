"""Main CLI entry point for the sim command."""

import argparse
import sys

from .chrono.cli import add_chrono_parser
from .gazebo.cli import add_gazebo_parser
from .output import die


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="sim", description="TrickFire simulation launcher")
    subparsers = parser.add_subparsers(dest="simulator", required=True)
    add_gazebo_parser(subparsers)
    add_chrono_parser(subparsers)
    return parser


def main(argv: list[str] | None = None) -> None:
    try:
        args = build_parser().parse_args(argv)
        args.handler(args)
    except KeyboardInterrupt:
        sys.exit(130)
    except Exception as error:  # noqa: BLE001 - top-level handler, report and exit
        die(str(error))


if __name__ == "__main__":
    main()
