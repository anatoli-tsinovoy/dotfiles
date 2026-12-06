"""Non-installing availability checks for DNF, pacman and the AUR."""

from __future__ import annotations

import http.client
import json
import os
import re
import tempfile
from collections.abc import Iterable, Mapping, Sequence
from pathlib import Path
from urllib.parse import urlencode
from urllib.request import urlopen

from plan import Node
from probe_support import ProbeError, run_probe


def _privileged(command: list[str]) -> list[str]:
    return ["sudo", "env", "LC_ALL=C", *command] if os.geteuid() != 0 else command


def _package(node: Node) -> str:
    return str(node.fields["package"])


def _dnf_matches(
    packages: set[str], *, installed: bool, root: Path, env: Mapping[str, str]
) -> set[str]:
    if not packages:
        return set()
    # Binary RPMs provide their own exact name as well as any virtual names.
    # Positional repoquery arguments do not resolve virtual names in DNF4 or DNF5.
    command = ["dnf", "-q", "-y", "--color=never"]
    if not installed:
        command += ["--refresh", "--setopt=*.skip_if_unavailable=False"]
    result = run_probe(
        _privileged(
            command
            + [
                "repoquery",
                "--installed" if installed else "--available",
                "--whatprovides=" + ",".join(sorted(packages)),
                r"--queryformat=::dotfiles-rpm:: %{name} %{arch}\n%{provides}\n",
            ]
        ),
        root=root,
        env=env,
    )
    diagnostics = "\n".join(
        line
        for line in result.stderr.splitlines()
        if re.search(
            r"^\s*error:|ignoring repositories|failed to download metadata|skipping.*unavailable",
            line,
            re.IGNORECASE,
        )
    )
    if diagnostics:
        raise ProbeError(f"DNF could not query package metadata:\n{diagnostics}")
    found = set()
    arch = None
    for line in result.stdout.splitlines():
        fields = line.split()
        if not fields:
            continue
        if len(fields) == 3 and fields[0] == "::dotfiles-rpm::":
            _, name, arch = fields
            if arch not in {"src", "nosrc"} and name in packages:
                found.add(name)
        elif arch is None:
            raise ProbeError(f"unexpected DNF repoquery output: {line!r}")
        # A capability is emitted as its name, optionally followed by op/version.
        elif arch not in {"src", "nosrc"} and fields[0] in packages:
            found.add(fields[0])
    return found


def probe_dnf(
    nodes: Sequence[Node], *, root: Path, env: Mapping[str, str]
) -> dict[str, str]:
    pending = {_package(node) for node in nodes}
    pending -= _dnf_matches(pending, installed=True, root=root, env=env)
    pending -= _dnf_matches(pending, installed=False, root=root, env=env)
    return {
        node.id: f"DNF package or provide {_package(node)!r} is not available"
        for node in nodes
        if _package(node) in pending
    }


def _pacman_command(program: str, env: Mapping[str, str]) -> str:
    prefix = env.get("PREFIX") if env.get("DOTFILES_TARGET") == "termux" else None
    return str(Path(prefix) / "bin" / program) if prefix else program


def _pacman_stdout(
    command: list[str], *, root: Path, env: Mapping[str, str], local: bool = False
) -> str:
    result = run_probe(command, root=root, env=env, allowed=(0, 1) if local else (0,))
    diagnostics = result.stderr.splitlines()
    if local:
        # Pacman can warn about uninitialized sync DBs even in a local-only query.
        diagnostics = [
            line
            for line in diagnostics
            if not re.fullmatch(
                r"warning: database file for '.+' does not exist \(use '-Sy' to download\)",
                line,
            )
        ]
    if diagnostics:
        raise ProbeError("pacman package query failed:\n" + "\n".join(diagnostics))
    if local and result.returncode == 1 and result.stdout.strip():
        raise ProbeError("pacman failed to list all installed packages")
    # A bare pacman -Qq can exit 1 silently when the local DB is empty.
    return result.stdout


def pacman_installed(
    packages: Iterable[str], *, root: Path, env: Mapping[str, str]
) -> set[str]:
    wanted = set(packages)
    if not wanted:
        return wanted
    pacman = _pacman_command("pacman", env)
    output = _pacman_stdout(
        [pacman, "-Qq", "--color=never"], root=root, env=env, local=True
    )
    return wanted.intersection(output.splitlines())


def _pacman_repos(*, root: Path, env: Mapping[str, str]) -> dict[str, set[str]]:
    conf = _pacman_command("pacman-conf", env)
    repos = _pacman_stdout([conf, "--repo-list"], root=root, env=env).splitlines()
    if not repos:
        raise ProbeError("pacman has no configured repositories")
    return {
        repo: set(
            _pacman_stdout(
                [conf, "--repo", repo, "Usage"],
                root=root,
                env=env,
            ).splitlines()
        )
        for repo in repos
    }


def _pacman_available(
    pending: set[str], *, root: Path, env: Mapping[str, str], refreshed: bool
) -> set[str]:
    conf = _pacman_command("pacman-conf", env)
    pacman = _pacman_command("pacman", env)
    repos = _pacman_repos(root=root, env=env)
    install_repos = [
        repo for repo, usage in repos.items() if usage & {"All", "Install"}
    ]
    if not install_repos:
        return set()
    query = [pacman, "-Slq", "--color=never"]
    if refreshed:
        output = _pacman_stdout([*query, "--", *install_repos], root=root, env=env)
        return pending.intersection(output.splitlines())

    # Refresh against real mirrors and configuration, but only write to a
    # disposable DBPath: a real host -Sy would enable partial upgrades.
    try:
        with tempfile.TemporaryDirectory(prefix="dotfiles-pacman-") as directory:
            database = Path(directory)
            # pacman's configured DownloadUser must be able to traverse DBPath.
            database.chmod(0o755)
            sync = database / "sync"
            sync.mkdir(mode=0o755)
            # libalpm initializes a local DB even for a sync-only operation.
            # Own the directory so cleanup can remove its root-written marker.
            (database / "local").mkdir(mode=0o755)
            nonsync = [
                repo for repo, usage in repos.items() if not usage & {"All", "Sync"}
            ]
            if nonsync:
                host_db = Path(
                    _pacman_stdout([conf, "DBPath"], root=root, env=env).strip()
                )
                # Usage without Sync explicitly keeps these DBs at their current state.
                # pacman never refreshes them, so only reference the host files.
                for repo in nonsync:
                    for suffix in (".db", ".db.sig"):
                        source = host_db / "sync" / (repo + suffix)
                        if source.exists():
                            (sync / source.name).symlink_to(source)
            options = ["--dbpath", directory, "--logfile", os.devnull]
            refresh = [pacman, "-Sy", "--noconfirm", *options]
            if env.get("DOTFILES_TARGET") != "termux":
                refresh = _privileged(refresh)
            # A successful refresh may emit mirror errors before another mirror
            # succeeds. The exit status covers repository-level sync failures.
            run_probe(refresh, root=root, env=env)
            output = _pacman_stdout(
                [*query, *options, "--", *install_repos], root=root, env=env
            )
    except OSError as error:
        raise ProbeError(
            f"could not use a temporary pacman database: {error}"
        ) from error
    return pending.intersection(output.splitlines())


def probe_pacman(
    nodes: Sequence[Node], *, root: Path, env: Mapping[str, str], refreshed: bool
) -> dict[str, str]:
    pending = {_package(node) for node in nodes}
    pending -= pacman_installed(pending, root=root, env=env)
    if pending:
        pending -= _pacman_available(pending, root=root, env=env, refreshed=refreshed)
    return {
        node.id: f"pacman package {_package(node)!r} is not available"
        for node in nodes
        if _package(node) in pending
    }


def _aur_response(url: str, expected: set[str]) -> dict[str, str]:
    try:
        with urlopen(url, timeout=30) as response:
            if response.status != 200:
                raise ProbeError(f"unexpected AUR RPC HTTP status {response.status}")
            data = json.load(response)
    except (OSError, http.client.HTTPException, ValueError, RecursionError) as error:
        raise ProbeError(f"AUR RPC request failed: {error}") from error
    if (
        not isinstance(data, dict)
        or data.get("version") != 5
        or data.get("type") != "multiinfo"
    ):
        detail = data.get("error") if isinstance(data, dict) else None
        raise ProbeError(
            f"invalid AUR RPC response: {detail or 'expected version 5 multiinfo'}"
        )
    results = data.get("results")
    count = data.get("resultcount")
    if not isinstance(results, list) or type(count) is not int or count != len(results):
        raise ProbeError(
            "invalid AUR RPC response: result count does not match results"
        )
    bases: dict[str, str] = {}
    for item in results:
        if not isinstance(item, dict):
            raise ProbeError("invalid AUR RPC response: result is not a package object")
        name, base = item.get("Name"), item.get("PackageBase")
        if (
            not isinstance(name, str)
            or name not in expected
            or name in bases
            or not isinstance(base, str)
            or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9@._+-]*", base)
        ):
            raise ProbeError(
                "invalid AUR RPC response: unexpected name or package base"
            )
        bases[name] = base
    return bases


def _aur_bases(packages: set[str]) -> dict[str, str]:
    endpoint = "https://aur.archlinux.org/rpc/v5/info?"
    bases: dict[str, str] = {}
    args: list[str] = []
    expected: set[str] = set()
    length = len(endpoint)
    for package in sorted(packages):
        arg = urlencode({"arg[]": package})
        if args and length + len(arg) > 4000:
            bases.update(_aur_response(endpoint + "&".join(args), expected))
            args = []
            expected = set()
            length = len(endpoint)
        args.append(arg)
        expected.add(package)
        length += len(arg) + 1
    if args:
        bases.update(_aur_response(endpoint + "&".join(args), expected))
    return bases


def probe_aur(
    nodes: Sequence[Node], *, root: Path, env: Mapping[str, str]
) -> dict[str, str]:
    pending = {_package(node) for node in nodes}
    pending -= pacman_installed(pending, root=root, env=env)
    bases = _aur_bases(pending)
    missing = {}
    for node in nodes:
        package = _package(node)
        if package not in pending:
            continue
        base = str(node.fields.get("base", package))
        if package not in bases:
            missing[node.id] = f"AUR package {package!r} is not available"
        elif bases[package] != base:
            missing[node.id] = (
                f"AUR package {package!r} is not available from base {base!r}"
            )
    return missing
