"""Execute the provider actions in a resolved installation plan."""

from __future__ import annotations

import json
import os
import shlex
import shutil
import subprocess
import tempfile
from collections.abc import Mapping, Sequence
from pathlib import Path

from plan import Node

_BREW_DIRECTIVES = {"formula": "brew", "cask": "cask", "uv": "uv"}


class ExecutionError(RuntimeError):
    """An installation plan node could not be executed."""


def describe(node: Node) -> str:
    """Describe the selected provider and its package or script target."""
    fields = node.fields
    if node.via == "brew":
        kind = (
            "tap"
            if "tap" in fields
            else next(kind for kind in _BREW_DIRECTIVES if kind in fields)
        )
        details = f"{kind} {fields[kind]}"
        if "url" in fields:
            details += f" ({fields['url']})"
        if fields.get("trusted"):
            details += "; trusted"
    elif node.via in {"shell-script", "bash-step"}:
        details = f"{fields['file']}:{fields['function']}"
    elif node.via == "system":
        details = f"executable {fields['executable']}"
    else:
        details = fields["package"]
        if node.via == "aur" and fields.get("base"):
            details += f" from AUR base {fields['base']}"
        if "python" in fields:
            details += f" (Python {fields['python']})"
    return f"{node.via}: {details}"


def _node_label(node: Node) -> str:
    return f"{node.id} ({describe(node)})"


def _environment(
    root: Path, *, target: str, arch: str, container: bool, force: bool
) -> dict[str, str]:
    env = os.environ.copy()
    env.update(
        {
            "DOTFILES_ROOT": str(root),
            "DOTFILES_TARGET": target,
            "DOTFILES_ARCH": arch,
            "DOTFILES_CONTAINER": "1" if container else "0",
            "DOTFILES_STOW_FORCE": "1" if force else "0",
        }
    )

    bun_install = env.get("BUN_INSTALL") or str(Path.home() / ".bun")
    cargo_home = env.get("CARGO_HOME") or str(Path.home() / ".cargo")
    additions = [
        str(Path.home() / ".local" / "bin"),
        str(Path(bun_install).expanduser() / "bin"),
        str(Path(cargo_home).expanduser() / "bin"),
    ]
    for variable in ("UV_INSTALL_DIR", "UV_TOOL_BIN_DIR", "PI_INSTALL_DIR"):
        if env.get(variable):
            additions.append(str(Path(env[variable]).expanduser()))

    entries = additions + env.get("PATH", os.defpath).split(os.pathsep)
    env["PATH"] = os.pathsep.join(dict.fromkeys(entry for entry in entries if entry))
    return env


def _run(
    nodes: Sequence[Node],
    command: Sequence[str],
    *,
    cwd: Path,
    env: Mapping[str, str],
) -> None:
    label = ", ".join(_node_label(node) for node in nodes)
    try:
        subprocess.run(
            list(command),
            cwd=cwd,
            env=env,
            check=True,
        )
    except OSError as error:
        raise ExecutionError(
            f"{label}: could not run {shlex.join(command)}: {error}"
        ) from error
    except subprocess.CalledProcessError as error:
        raise ExecutionError(
            f"{label}: {shlex.join(command)} failed with exit status {error.returncode}"
        ) from error


def _privileged(command: Sequence[str]) -> list[str]:
    return list(command) if os.geteuid() == 0 else ["sudo", *command]


def _pacman_installed(
    package: str, node: Node, *, root: Path, env: Mapping[str, str]
) -> bool:
    command = ["pacman", "-Q", package]
    label = _node_label(node)
    try:
        result = subprocess.run(
            command,
            cwd=root,
            env=dict(env),
            text=True,
            capture_output=True,
            check=False,
        )
    except OSError as error:
        raise ExecutionError(
            f"{label}: could not check pacman status with {shlex.join(command)}: {error}"
        ) from error
    return result.returncode == 0


def _preflight_aur(
    nodes: Sequence[Node], *, root: Path, env: Mapping[str, str]
) -> None:
    if os.geteuid() != 0:
        return
    missing = [
        node
        for node in nodes
        if node.via == "aur"
        and not _pacman_installed(str(node.fields["package"]), node, root=root, env=env)
    ]
    if missing:
        packages = ", ".join(_node_label(node) for node in missing)
        raise ExecutionError(
            f"{packages}: missing AUR packages cannot be installed as root; "
            "AUR PKGBUILDs must be built by a regular user. Re-run ./install.sh "
            "from an Arch user account with sudo access (do not run it with sudo)."
        )


def _aur_packagelist(node: Node, *, cwd: Path, env: Mapping[str, str]) -> list[Path]:
    command = ["makepkg", "--packagelist"]
    try:
        result = subprocess.run(
            command,
            cwd=cwd,
            env=dict(env),
            text=True,
            stdout=subprocess.PIPE,
            check=False,
        )
    except OSError as error:
        raise ExecutionError(
            f"{_node_label(node)}: could not run {shlex.join(command)}: {error}"
        ) from error
    if result.returncode:
        raise ExecutionError(
            f"{_node_label(node)}: {shlex.join(command)} failed with exit status "
            f"{result.returncode}"
        )
    artifacts = [
        Path(line.strip()) for line in result.stdout.splitlines() if line.strip()
    ]
    if not artifacts:
        raise ExecutionError(
            f"{_node_label(node)}: makepkg --packagelist returned no package artifacts"
        )
    return artifacts


def _aur_artifact_package(artifact: Path) -> str | None:
    stem, marker, extension = artifact.name.rpartition(".pkg.tar")
    if not marker or (extension and not extension.startswith(".")):
        return None
    parts = stem.rsplit("-", 3)
    if len(parts) != 4 or not all(parts):
        return None
    return parts[0]


def _apply_aur(node: Node, *, root: Path, env: Mapping[str, str]) -> None:
    package = str(node.fields["package"])
    if _pacman_installed(package, node, root=root, env=env):
        return
    if os.geteuid() == 0:
        _preflight_aur([node], root=root, env=env)
    for executable in ("git", "makepkg", "pacman", "sudo"):
        if not shutil.which(executable, path=env.get("PATH")):
            raise ExecutionError(
                f"{_node_label(node)}: required command {executable!r} is missing; "
                "install Arch base-devel and git, and run as a regular user with sudo access"
            )

    base = str(node.fields.get("base", package))
    with tempfile.TemporaryDirectory(prefix="dotfiles-aur-") as directory:
        work = Path(directory)
        checkout = work / "source"
        package_dir = work / "packages"
        package_dir.mkdir()
        _run(
            [node],
            [
                "git",
                "clone",
                "--",
                f"https://aur.archlinux.org/{base}.git",
                str(checkout),
            ],
            cwd=root,
            env=env,
        )

        build_env = dict(env)
        build_env["PKGDEST"] = str(package_dir)
        package_root = package_dir.resolve(strict=True)
        work_root = work.resolve(strict=True)
        _run(
            [node],
            ["makepkg", "--syncdeps", "--noconfirm"],
            cwd=checkout,
            env=build_env,
        )
        artifacts = _aur_packagelist(node, cwd=checkout, env=build_env)
        selected = [
            artifact
            for artifact in artifacts
            if _aur_artifact_package(artifact) == package
        ]
        if len(selected) != 1:
            raise ExecutionError(
                f"{_node_label(node)}: AUR base {base!r} does not produce exactly "
                f"one archive for package {package!r}"
            )
        artifact = selected[0]
        if not artifact.is_absolute():
            artifact = checkout / artifact
        try:
            current_package_root = package_dir.resolve(strict=True)
            artifact = artifact.resolve(strict=True)
            package_root_stat = package_root.stat()
            artifact_stat = artifact.stat()
        except OSError as error:
            raise ExecutionError(
                f"{_node_label(node)}: could not verify the selected AUR artifact: {error}"
            ) from error
        if (
            current_package_root != package_root
            or not package_root.is_relative_to(work_root)
            or package_root_stat.st_uid != os.geteuid()
            or not artifact.is_relative_to(package_root)
            or artifact_stat.st_uid != os.geteuid()
            or not artifact.is_file()
        ):
            raise ExecutionError(
                f"{_node_label(node)}: selected AUR artifact must be a file owned "
                "by the builder inside the temporary PKGDEST"
            )
        _run(
            [node],
            _privileged(["pacman", "-U", "--noconfirm", str(artifact)]),
            cwd=root,
            env=env,
        )


def _apt_installed(
    package: str, node: Node, *, root: Path, env: Mapping[str, str]
) -> bool:
    command = ["dpkg-query", "-W", "-f=${db:Status-Status}", "--", package]
    label = _node_label(node)
    try:
        result = subprocess.run(
            command,
            cwd=root,
            env=dict(env),
            text=True,
            capture_output=True,
            check=False,
        )
    except OSError as error:
        raise ExecutionError(
            f"{label}: could not check dpkg status with {shlex.join(command)}: {error}"
        ) from error
    return result.returncode == 0 and result.stdout.strip() == "installed"


def _apply_apt(nodes: Sequence[Node], *, root: Path, env: Mapping[str, str]) -> None:
    missing = [
        node
        for node in nodes
        if not _apt_installed(node.fields["package"], node, root=root, env=env)
    ]
    if not missing:
        return
    command = _privileged(
        [
            "apt-get",
            "-o",
            "Dpkg::Options::=--force-confdef",
            "-o",
            "Dpkg::Options::=--force-confnew",
            "install",
            "-y",
            *(node.fields["package"] for node in missing),
        ]
    )
    _run(missing, command, cwd=root, env=env)


def _brew_tap(node: Node, *, root: Path, env: Mapping[str, str]) -> None:
    fields = node.fields
    tap = str(fields["tap"])
    command = ["brew", "tap", tap]
    if fields.get("url"):
        command.append(str(fields["url"]))
    _run([node], command, cwd=root, env=env)

    if not fields.get("trusted"):
        return
    supported = subprocess.run(
        ["brew", "help", "trust"],
        cwd=root,
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    if supported.returncode == 0:
        _run([node], ["brew", "trust", tap], cwd=root, env=env)


def _apply_brew_bundle(
    nodes: Sequence[Node], *, root: Path, env: Mapping[str, str]
) -> None:
    lines = []
    for node in nodes:
        kind = next(kind for kind in _BREW_DIRECTIVES if kind in node.fields)
        line = f"{_BREW_DIRECTIVES[kind]} {json.dumps(node.fields[kind])}"
        if kind == "formula" and node.fields.get("trusted") is True:
            line += ", trusted: true"
        lines.append(line)
    # Keep the terminal available to Brew and the installers it launches.
    with tempfile.TemporaryDirectory(prefix="dotfiles-bundle-") as directory:
        brewfile = Path(directory) / "Brewfile"
        brewfile.write_text("\n".join(lines) + "\n", encoding="utf-8")
        _run(
            nodes,
            ["brew", "bundle", f"--file={brewfile}", "--verbose"],
            cwd=root,
            env=env,
        )


def _batch_kind(node: Node) -> str | None:
    kind = node.via
    if kind in {"apt", "pkg", "dnf", "pacman"}:
        return kind
    if kind == "brew" and "tap" not in node.fields:
        return "brew"
    return None


def _apply_native(
    nodes: Sequence[Node],
    kind: str,
    *,
    root: Path,
    env: Mapping[str, str],
    arch_upgraded: bool = False,
) -> None:
    packages = [str(node.fields["package"]) for node in nodes]
    if kind == "pkg":
        command = ["pkg", "install", "-y", *packages]
    elif kind == "dnf":
        command = _privileged(["dnf", "install", "-y", *packages])
    elif kind == "pacman":
        mode = "-S" if arch_upgraded else "-Syu"
        command = _privileged(["pacman", mode, "--needed", "--noconfirm", *packages])
    else:
        raise ExecutionError(f"unsupported native provider {kind!r}")
    _run(nodes, command, cwd=root, env=env)


def _install_one(node: Node, *, root: Path, env: Mapping[str, str]) -> None:
    provider = node.fields
    kind = node.via

    executable = provider.get("executable")
    if (
        kind in {"uv", "bun"}
        and executable
        and shutil.which(str(executable), path=env.get("PATH"))
    ):
        return

    if kind == "brew":
        _brew_tap(node, root=root, env=env)
    elif kind == "aur":
        _apply_aur(node, root=root, env=env)
    elif kind == "uv":
        command = ["uv", "tool", "install"]
        if provider.get("python"):
            command.extend(["--python", str(provider["python"])])
        command.append(str(provider["package"]))
        _run([node], command, cwd=root, env=env)
    elif kind == "bun":
        command = ["bun", "install", "-g", str(provider["package"])]
        if "minimum_release_age" in provider:
            command.extend(
                ["--minimum-release-age", str(provider["minimum_release_age"])]
            )
        if provider.get("ignore_scripts"):
            command.append("--ignore-scripts")
        _run([node], command, cwd=root, env=env)
    elif kind == "system":
        system_executable = str(provider["executable"])
        if not shutil.which(system_executable, path=env.get("PATH")):
            raise ExecutionError(
                f"{_node_label(node)}: required executable {system_executable!r} is not on PATH"
            )
    elif kind in {"shell-script", "bash-step"}:
        script = (
            'cd -- "$1"\n'
            'source "$2"\n'
            'if ! declare -F -- "$3" >/dev/null; then\n'
            '  printf "install: function %s not found in %s\\n" "$3" "$2" >&2\n'
            "  exit 127\n"
            "fi\n"
            '"$3"\n'
        )
        script_file = (root / str(provider["file"])).resolve()
        command = [
            "bash",
            "-euo",
            "pipefail",
            "-c",
            script,
            "install-step",
            str(root.resolve()),
            str(script_file),
            str(provider["function"]),
        ]
        _run([node], command, cwd=root, env=env)
    else:
        raise ExecutionError(f"{_node_label(node)}: unsupported provider {kind!r}")


def apply(
    root: Path,
    plan: list[Node],
    *,
    target: str,
    arch: str,
    container: bool,
    force: bool,
    termux_upgraded: bool = False,
    arch_upgraded: bool = False,
) -> None:
    """Execute selected plan nodes in topological order, batching safe neighbors."""
    root = Path(root).resolve()
    env = _environment(root, target=target, arch=arch, container=container, force=force)
    _preflight_aur(plan, root=root, env=env)

    apt_updated = False
    pkg_upgraded = target == "termux" and termux_upgraded
    arch_upgraded = target == "arch" and arch_upgraded
    index = 0
    while index < len(plan):
        node = plan[index]
        kind = _batch_kind(node)
        if kind is None:
            _install_one(node, root=root, env=env)
            index += 1
            continue

        batch = [node]
        included = {node.id}
        cursor = index + 1
        while cursor < len(plan):
            following = plan[cursor]
            if _batch_kind(following) != kind or (set(following.needs) & included):
                break
            batch.append(following)
            included.add(following.id)
            cursor += 1

        if kind == "apt":
            if not apt_updated:
                _run(batch, _privileged(["apt-get", "update"]), cwd=root, env=env)
                apt_updated = True
            _apply_apt(batch, root=root, env=env)
        elif kind == "pkg":
            if not pkg_upgraded:
                _run(batch, ["pkg", "upgrade", "-y"], cwd=root, env=env)
                pkg_upgraded = True
            _apply_native(batch, kind, root=root, env=env)
        elif kind == "brew":
            _apply_brew_bundle(batch, root=root, env=env)
        else:
            _apply_native(
                batch,
                kind,
                root=root,
                env=env,
                arch_upgraded=arch_upgraded,
            )
            if kind == "pacman":
                arch_upgraded = True

        index += len(batch)
