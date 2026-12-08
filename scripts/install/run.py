"""Resolve and run the dotfiles installation graph."""

import argparse
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys

from plan import CatalogError, TARGETS, UBUNTU_USER_TARGET, load_plan, normalize_arch
from providers import ExecutionError, apply, describe


ROOT = Path(__file__).resolve().parents[2]


def inside_container() -> bool:
    if os.environ.get("container") or any(
        Path(marker).exists() for marker in ("/.dockerenv", "/run/.containerenv")
    ):
        return True
    try:
        cgroup = Path("/proc/1/cgroup").read_text()
    except OSError:
        return False
    return any(
        name in cgroup for name in ("docker", "kubepods", "libpod", "containerd")
    )


def _on_ubuntu() -> bool:
    if (
        platform.system() != "Linux"
        or os.environ.get("TERMUX_VERSION")
        or "com.termux" in os.environ.get("PREFIX", "")
    ):
        return False
    try:
        return platform.freedesktop_os_release().get("ID") == "ubuntu"
    except OSError:
        return False


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", choices=TARGETS, required=True)
    parser.add_argument("--scope", choices=("system", "user"), default="system")
    parser.add_argument("--arch", default=platform.machine())
    machine = parser.add_mutually_exclusive_group()
    machine.add_argument("--container", dest="container", action="store_true")
    machine.add_argument("--host", dest="container", action="store_false")
    parser.set_defaults(container=None)
    parser.add_argument("--plan", action="store_true")
    parser.add_argument(
        "--termux-upgraded", action="store_true", help=argparse.SUPPRESS
    )
    parser.add_argument("--force", action="store_true")
    parser.add_argument("--arch-upgraded", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    user_scope = args.scope == "user"
    if user_scope:
        if args.target != "ubuntu":
            parser.error("--scope user is only available on Ubuntu")
        if not args.plan:
            if os.geteuid() == 0:
                parser.error(
                    "--scope user must not run as root; rerun as your regular user"
                )
            if not _on_ubuntu():
                parser.error("--scope user can only apply on Ubuntu")
    if args.termux_upgraded and args.target != "termux":
        parser.error("--termux-upgraded is only valid for Termux")
    if args.arch_upgraded and args.target != "arch":
        parser.error("--arch-upgraded is only valid for Arch")

    arch = normalize_arch(args.arch)
    container = inside_container() if args.container is None else args.container
    try:
        target = UBUNTU_USER_TARGET if user_scope else args.target
        nodes = load_plan(ROOT, target, arch, container)
        if args.plan:
            location = "container" if container else "host"
            print(f"Target: {args.target}, {arch}, {location}")
            if user_scope:
                print("Scope: user")
                system_nodes = load_plan(ROOT, args.target, arch, container)
                excluded = {node.id for node in system_nodes} - {
                    node.id for node in nodes
                }
                print(
                    f"Excluded from system plan: {', '.join(sorted(excluded)) or 'none'}"
                )
            for node in nodes:
                print(f"{node.id}: {describe(node)}")
                if node.fallback is not None:
                    print(
                        f"  fallback (if the primary is unavailable): "
                        f"{describe(node.fallback)}"
                    )
                    fallback_only = tuple(
                        need for need in node.fallback.needs if need not in node.needs
                    )
                    if fallback_only:
                        print(f"    fallback-only needs: {', '.join(fallback_only)}")
            return 0

        if args.target == "macos" and not shutil.which("brew"):
            subprocess.run(
                [
                    "bash",
                    "-euo",
                    "pipefail",
                    "-c",
                    'source "$1"; ensure_homebrew',
                    "install-bootstrap",
                    str(ROOT / "install.sh"),
                ],
                check=True,
            )
        apply(
            ROOT,
            nodes,
            target=args.target,
            scope=args.scope,
            arch=arch,
            container=container,
            force=args.force,
            termux_upgraded=args.termux_upgraded,
            arch_upgraded=args.arch_upgraded,
        )
    except (
        CatalogError,
        ExecutionError,
        OSError,
        subprocess.CalledProcessError,
    ) as error:
        print(f"install: {error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130

    print("Bootstrap complete! Open a new shell to apply changes.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
