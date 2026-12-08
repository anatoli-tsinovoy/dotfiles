"""Execute the provider actions in a resolved installation plan."""

from __future__ import annotations

import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
from collections.abc import Mapping, Sequence
from dataclasses import replace
from pathlib import Path

from github_release import (
    GitHubError,
    GitHubUnavailable,
    ReleaseAsset,
    install_release,
    resolve_release,
)
from plan import Node, order_plan
from probe_support import ProbeError, run_probe
from registry_probes import probe_brew, probe_bun, probe_uv
from repo_probes import pacman_installed, probe_aur, probe_dnf, probe_pacman

_BREW_DIRECTIVES = {"formula": "brew", "cask": "cask", "uv": "uv"}
_NATIVE_PROVIDERS = ("apt", "pkg", "dnf", "pacman")
_EXECUTABLE_PROVIDERS = {"bun", "github", "uv"}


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
    elif node.via == "github":
        details = f"{fields['repo']} latest {fields['asset']} → {fields['executable']}"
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
    root: Path, *, target: str, arch: str, container: bool, force: bool, scope: str
) -> dict[str, str]:
    env = os.environ.copy()
    env.update(
        {
            "DOTFILES_ROOT": str(root),
            "DOTFILES_TARGET": target,
            "DOTFILES_SCOPE": scope,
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


def _apt_install_command(
    nodes: Sequence[Node], *, executable: str = "apt-get", simulate: bool = False
) -> list[str]:
    command = [
        executable,
        "-o",
        "Dpkg::Options::=--force-confdef",
        "-o",
        "Dpkg::Options::=--force-confnew",
    ]
    if simulate:
        command.append("--simulate")
    command.extend(
        [
            "install",
            "-y",
            *(str(node.fields["package"]) for node in nodes),
        ]
    )
    return command


def _pkg_tool(name: str, env: Mapping[str, str]) -> str:
    prefix = env.get("PREFIX")
    return str(Path(prefix) / "bin" / name) if prefix else name


def _pkg_backend(env: Mapping[str, str]) -> str:
    manager = env.get("TERMUX_APP_PACKAGE_MANAGER")
    if not manager:
        package_format = env.get("TERMUX_MAIN_PACKAGE_FORMAT")
        manager = "apt" if package_format == "debian" else package_format
    if not manager:
        if shutil.which(_pkg_tool("apt-get", env), path=env.get("PATH")):
            return "apt"
        if shutil.which(_pkg_tool("pacman", env), path=env.get("PATH")):
            return "pacman"
        raise ProbeError("neither apt-get nor pacman is executable for Termux pkg")
    if manager not in {"apt", "pacman"}:
        raise ProbeError(f"unsupported Termux package manager: {manager!r}")
    return manager


def _probe_apt(
    nodes: Sequence[Node],
    *,
    root: Path,
    env: Mapping[str, str],
    termux: bool,
    refreshed: bool,
) -> dict[str, str]:
    executable = _pkg_tool("apt-get", env) if termux else "apt-get"
    if not refreshed:
        command = [executable, "-o", "APT::Update::Error-Mode=any", "update"]
        _run(nodes, command if termux else _privileged(command), cwd=root, env=env)

    unavailable: dict[str, str] = {}
    pending = nodes if termux else _apt_missing(nodes, root=root, env=env)
    while pending:
        command = _apt_install_command(pending, executable=executable, simulate=True)
        if not termux:
            command = _privileged(command)
            if command[0] == "sudo":
                command[1:1] = ["env", "LC_ALL=C"]
        result = run_probe(command, root=root, env=env, allowed=(0, 100))
        if result.returncode == 0:
            break

        diagnostics = "\n".join(
            part.rstrip() for part in (result.stdout, result.stderr) if part.strip()
        )
        errors = {line for line in diagnostics.splitlines() if line.startswith("E:")}
        recognized = set()
        remaining = []
        for node in pending:
            package = node.fields["package"]
            expected = {
                f"E: Unable to locate package {package}",
                f"E: Package '{package}' has no installation candidate",
            }
            if reasons := errors & expected:
                unavailable[node.id] = "; ".join(sorted(reasons))
                recognized.update(reasons)
            else:
                remaining.append(node)

        if not recognized or errors - recognized:
            raise ProbeError(
                f"{shlex.join(command)} simulation failed with exit status "
                f"{result.returncode}\n{diagnostics}"
            )
        # Simulate the rest together; removing missing packages can reveal another
        # missing package or a fatal resolver problem in the remaining transaction.
        pending = remaining
    return unavailable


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


def _aur_requires_regular_user(nodes: Sequence[Node]) -> ExecutionError:
    labels = ", ".join(_node_label(node) for node in nodes)
    return ExecutionError(
        f"{labels}: missing AUR packages cannot be installed as root; "
        "AUR PKGBUILDs must be built by a regular user. Re-run ./install.sh "
        "from an Arch user account with sudo access (do not run it with sudo)."
    )


def _apply_aur(node: Node, *, root: Path, env: Mapping[str, str]) -> None:
    package = str(node.fields["package"])
    try:
        if package in pacman_installed([package], root=root, env=env):
            return
    except ProbeError as error:
        raise ExecutionError(f"{_node_label(node)}: {error}") from error
    if os.geteuid() == 0:
        raise _aur_requires_regular_user([node])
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


def _apt_missing(
    nodes: Sequence[Node], *, root: Path, env: Mapping[str, str]
) -> list[Node]:
    missing = []
    for node in nodes:
        command = [
            "dpkg-query",
            "-W",
            "-f=${db:Status-Status}",
            "--",
            node.fields["package"],
        ]
        try:
            result = run_probe(command, root=root, env=env, allowed=(0, 1))
        except ProbeError as error:
            raise ExecutionError(f"{_node_label(node)}: {error}") from error
        if result.returncode == 1 or result.stdout.strip() != "installed":
            missing.append(node)
    return missing


def _apply_apt(nodes: Sequence[Node], *, root: Path, env: Mapping[str, str]) -> None:
    missing = _apt_missing(nodes, root=root, env=env)
    if not missing:
        return
    _run(missing, _privileged(_apt_install_command(missing)), cwd=root, env=env)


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
    if kind in _NATIVE_PROVIDERS:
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
    try:
        if kind == "pacman" or (kind == "pkg" and _pkg_backend(env) == "pacman"):
            # Sync targets are resolved before --needed checks installed versions.
            # Do not pass locally installed packages that may be absent from repos.
            installed = pacman_installed(packages, root=root, env=env)
            if installed:
                packages = [package for package in packages if package not in installed]
            if not packages and (kind == "pkg" or arch_upgraded):
                return
    except ProbeError as error:
        labels = ", ".join(_node_label(node) for node in nodes)
        raise ExecutionError(f"{labels}: {error}") from error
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


def _install_one(
    node: Node, *, root: Path, env: Mapping[str, str], release: ReleaseAsset | None
) -> None:
    provider = node.fields
    kind = node.via

    if kind == "github":
        assert release is not None
        try:
            install_release(
                release, str(provider["executable"]), Path.home() / ".local" / "bin"
            )
        except GitHubError as error:
            raise ExecutionError(f"{_node_label(node)}: {error}") from error
    elif kind == "brew":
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


def _probe_native(
    plan: Sequence[Node],
    checked: set[str],
    apt_refreshed: set[str],
    *,
    root: Path,
    env: Mapping[str, str],
    arch_upgraded: bool,
    pkg_upgraded: bool,
) -> dict[str, str]:
    groups: dict[str, list[Node]] = {}
    for node in plan:
        if node.via in _NATIVE_PROVIDERS and node.id not in checked:
            groups.setdefault(node.via, []).append(node)

    unavailable: dict[str, str] = {}
    for kind in _NATIVE_PROVIDERS:
        if not (nodes := groups.get(kind)):
            continue
        try:
            backend = _pkg_backend(env) if kind == "pkg" else kind
            if backend == "apt":
                missing = _probe_apt(
                    nodes,
                    root=root,
                    env=env,
                    termux=kind == "pkg",
                    refreshed=kind in apt_refreshed,
                )
                apt_refreshed.add(kind)
            elif backend == "dnf":
                missing = probe_dnf(nodes, root=root, env=env)
            else:
                missing = probe_pacman(
                    nodes,
                    root=root,
                    env=env,
                    refreshed=pkg_upgraded if kind == "pkg" else arch_upgraded,
                )
        except ProbeError as error:
            labels = ", ".join(_node_label(node) for node in nodes)
            raise ExecutionError(
                f"{labels}: availability check failed: {error}"
            ) from error
        unavailable.update(missing)
        checked.update(node.id for node in nodes)
    return unavailable


def _probe_root_aur(
    plan: Sequence[Node], checked: set[str], *, root: Path, env: Mapping[str, str]
) -> tuple[dict[str, str], list[Node]]:
    # Fail before catalog transactions if root would have to build a PKGBUILD.
    # Root may still use an installed package or an unavailable package's fallback.
    nodes = [node for node in plan if node.via == "aur" and node.id not in checked]
    if not nodes:
        return {}, []
    try:
        installed = pacman_installed(
            (str(node.fields["package"]) for node in nodes), root=root, env=env
        )
        pending = [node for node in nodes if node.fields["package"] not in installed]
        unavailable = probe_aur(pending, root=root, env=env) if pending else {}
    except ProbeError as error:
        labels = ", ".join(_node_label(node) for node in nodes)
        raise ExecutionError(f"{labels}: availability check failed: {error}") from error
    checked.update(node.id for node in nodes)
    return unavailable, [node for node in pending if node.id not in unavailable]


def _probe_staged(
    batch: Sequence[Node], *, root: Path, env: Mapping[str, str]
) -> tuple[dict[str, str], ReleaseAsset | None]:
    node = batch[0]
    try:
        if node.via == "github":
            try:
                return {}, resolve_release(node.fields)
            except GitHubUnavailable as error:
                return {node.id: str(error)}, None
        if node.via == "system":
            executable = str(node.fields["executable"])
            if not shutil.which(executable, path=env.get("PATH")):
                return {
                    node.id: f"required executable {executable!r} is not on PATH"
                }, None
        elif node.via == "aur":
            return probe_aur(batch, root=root, env=env), None
        elif node.via == "brew":
            return probe_brew(batch, root=root, env=env), None
        elif node.via == "bun":
            return probe_bun(batch, root=root, env=env), None
        elif node.via == "uv":
            return probe_uv(batch, root=root, env=env), None
    except (ProbeError, GitHubError) as error:
        labels = ", ".join(_node_label(member) for member in batch)
        raise ExecutionError(f"{labels}: availability check failed: {error}") from error
    return {}, None


def _fallback_plan(
    pending: Sequence[Node], unavailable: Mapping[str, str], completed: set[str]
) -> list[Node]:
    affected = [node for node in pending if node.id in unavailable]
    if any(node.fallback is None for node in affected):
        entries = []
        for node in affected:
            fallback = (
                "no supported fallback"
                if node.fallback is None
                else f"fallback: {_node_label(node.fallback)}"
            )
            entries.append(f"{_node_label(node)}: {unavailable[node.id]} ({fallback})")
        raise ExecutionError(
            "Unavailable installation targets:\n  " + "\n  ".join(entries)
        )

    replacements = {}
    for node in affected:
        fallback = node.fallback
        assert fallback is not None
        replacements[node.id] = fallback
        print(
            f"install: {_node_label(node)} is unavailable: {unavailable[node.id]}; "
            f"using fallback for {node.id}: {_node_label(fallback)}",
            file=sys.stderr,
        )
    return order_plan(
        replace(node, needs=tuple(need for need in node.needs if need not in completed))
        for node in (replacements.get(node.id, node) for node in pending)
    )


def apply(
    root: Path,
    plan: list[Node],
    *,
    target: str,
    arch: str,
    container: bool,
    force: bool,
    scope: str = "system",
    termux_upgraded: bool = False,
    arch_upgraded: bool = False,
) -> None:
    """Execute selected plan nodes in topological order, batching safe neighbors."""
    running_as_root = os.geteuid() == 0
    if scope == "user":
        if target != "ubuntu":
            raise ExecutionError("--scope user is only supported on Ubuntu")
        if running_as_root:
            raise ExecutionError("--scope user must be run as a non-root user")
    root = Path(root).resolve()
    env = _environment(
        root, target=target, arch=arch, container=container, force=force, scope=scope
    )
    pkg_upgraded = target == "termux" and termux_upgraded
    arch_upgraded = target == "arch" and arch_upgraded
    completed: set[str] = set()
    checked: set[str] = set()
    apt_refreshed: set[str] = set()
    while plan:
        unavailable = _probe_native(
            plan,
            checked,
            apt_refreshed,
            root=root,
            env=env,
            arch_upgraded=arch_upgraded,
            pkg_upgraded=pkg_upgraded,
        )
        if unavailable:
            plan = _fallback_plan(plan, unavailable, completed)
            checked.difference_update(unavailable)
            continue
        if running_as_root:
            unavailable, blocked = _probe_root_aur(plan, checked, root=root, env=env)
            if unavailable:
                plan = _fallback_plan(plan, unavailable, completed)
                checked.difference_update(unavailable)
            if blocked:
                raise _aur_requires_regular_user(blocked)
            if unavailable:
                continue

        index = 0
        while index < len(plan):
            node = plan[index]
            executable = node.fields.get("executable")
            if (
                node.via in _EXECUTABLE_PROVIDERS
                and executable
                and shutil.which(str(executable), path=env["PATH"])
            ):
                completed.add(node.id)
                index += 1
                continue

            kind = _batch_kind(node)
            batch = [node]
            cursor = index + 1
            if kind is not None:
                included = {node.id}
                while cursor < len(plan):
                    following = plan[cursor]
                    if _batch_kind(following) != kind or not included.isdisjoint(
                        following.needs
                    ):
                        break
                    batch.append(following)
                    included.add(following.id)
                    cursor += 1

            release = None
            if kind not in _NATIVE_PROVIDERS and node.id not in checked:
                unavailable, release = _probe_staged(batch, root=root, env=env)
                if unavailable:
                    plan = _fallback_plan(plan[index:], unavailable, completed)
                    break

            if kind == "apt":
                _apply_apt(batch, root=root, env=env)
            elif kind == "pkg":
                if not pkg_upgraded:
                    _run(batch, ["pkg", "upgrade", "-y"], cwd=root, env=env)
                    pkg_upgraded = True
                _apply_native(batch, kind, root=root, env=env)
            elif kind == "brew":
                _apply_brew_bundle(batch, root=root, env=env)
            elif kind in {"dnf", "pacman"}:
                _apply_native(
                    batch, kind, root=root, env=env, arch_upgraded=arch_upgraded
                )
                if kind == "pacman":
                    arch_upgraded = True
            elif node.via != "system":
                _install_one(node, root=root, env=env, release=release)

            completed.update(member.id for member in batch)
            index = cursor
        else:
            return
