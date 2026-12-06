"""Read-only availability checks for the staged Brew, Bun, and uv providers.

The managers may populate metadata caches. Probes do not install packages,
execute lifecycle scripts, or change taps/global tool installs. They prove
registry availability, not that the install will succeed. In particular,
private Git tap failures, untapped redirects, unsupported source-only uv
resolution, and ambiguous manager diagnostics do not activate a fallback.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import sys
import tempfile
import tomllib
from collections.abc import Mapping, Sequence
from pathlib import Path
from subprocess import CompletedProcess

from plan import Node
from probe_support import ProbeError, run_probe


def _failure(label: str, result: CompletedProcess[str]) -> ProbeError:
    diagnostic = "\n".join(
        text.strip() for text in (result.stderr, result.stdout) if text.strip()
    )
    return ProbeError(
        f"{label}: exit status {result.returncode}: {diagnostic or 'no diagnostic'}"
    )


def _json(text: str, label: str):
    try:
        return json.loads(text)
    except ValueError as error:
        raise ProbeError(f"{label}: invalid JSON output") from error


def _has_executable(node: Node, env: Mapping[str, str]) -> bool:
    executable = node.fields.get("executable")
    return bool(executable and shutil.which(executable, path=env.get("PATH")))


def _tap_info(tap: str, *, root: Path, env: Mapping[str, str]) -> dict:
    result = run_probe(["brew", "tap-info", "--json=v1", tap], root=root, env=env)
    info = _json(result.stdout, f"Brew tap {tap!r}")
    if (
        not isinstance(info, list)
        or len(info) != 1
        or not isinstance(info[0], dict)
        or info[0].get("name") != tap.lower().replace("/homebrew-", "/", 1)
        or type(info[0].get("installed")) is not bool
    ):
        raise ProbeError(f"Brew tap {tap!r}: unexpected tap-info response")
    return info[0]


def _tap_remote(tap: str) -> str:
    owner, repo = tap.lower().split("/", 1)
    return f"https://github.com/{owner}/homebrew-{repo.removeprefix('homebrew-')}"


def _check_tap_policy(tap: str, env: Mapping[str, str]) -> None:
    # Brew accepts repository references as well as tap names. Do not second-guess
    # that policy or confirm availability via Git when Brew may forbid the tap.
    if env.get("HOMEBREW_ALLOWED_TAPS") or env.get("HOMEBREW_FORBIDDEN_TAPS"):
        raise ProbeError(
            f"Brew tap {tap!r}: automatic tapping under a custom tap policy cannot be probed"
        )


def _probe_tap(node: Node, *, root: Path, env: Mapping[str, str]) -> None:
    tap = node.fields["tap"]
    info = _tap_info(tap, root=root, env=env)
    url = node.fields.get("url")
    if info["installed"]:
        if url and info.get("remote") != url:
            raise ProbeError(
                f"Brew tap {tap!r}: already installed from a different remote"
            )
        return
    _check_tap_policy(tap, env)
    # A Git failure (even 'repository not found' on GitHub) can be a permission
    # failure. It is not evidence that the tap is absent.
    run_probe(["git", "ls-remote", "--", url or _tap_remote(tap)], root=root, env=env)


def _remote_brew_package(
    tap: str, package: str, kind: str, *, root: Path, env: Mapping[str, str]
) -> bool:
    """Look in an untapped repository without tapping it or loading its Ruby."""
    _check_tap_policy(tap, env)
    with tempfile.TemporaryDirectory(prefix="dotfiles-tap-probe-") as directory:
        checkout = Path(directory)
        run_probe(
            [
                "git",
                "clone",
                "--quiet",
                "--no-checkout",
                "--depth=1",
                "--filter=blob:none",
                "--",
                _tap_remote(tap),
                directory,
            ],
            root=root,
            env=env,
        )
        tree = run_probe(
            ["git", "ls-tree", "-r", "--name-only", "-z", "HEAD"],
            root=checkout,
            env=env,
        )
        files = set(tree.stdout.rstrip("\0").split("\0"))
        basename = f"{package}.rb"
        if kind == "cask":
            found = any(
                path.startswith("Casks/") and path.rpartition("/")[2] == basename
                for path in files
            )
        else:
            formula_dir = next(
                (
                    prefix
                    for prefix in ("Formula/", "HomebrewFormula/")
                    if any(path.startswith(prefix) for path in files)
                ),
                "",
            )
            found = (
                any(
                    path.startswith(formula_dir) and path.rpartition("/")[2] == basename
                    for path in files
                )
                if formula_dir
                else basename in files
            )
            found = found or f"Aliases/{package}" in files
        if found:
            return True
        for redirects in (f"{kind}_renames.json", "tap_migrations.json"):
            if redirects not in files:
                continue
            result = run_probe(
                ["git", "show", f"HEAD:{redirects}"], root=checkout, env=env
            )
            mapping = _json(result.stdout, f"Brew tap {tap!r} {redirects}")
            if not isinstance(mapping, dict) or package in mapping:
                raise ProbeError(
                    f"Brew {kind} {package!r}: cannot verify redirects from untapped repository {tap!r}"
                )
        return False


def _brew_absence(
    output: str, kind: str, names: Mapping[str, list[Node]]
) -> str | None:
    lines = output.strip().splitlines()
    if not lines:
        return None
    first, *rest = lines
    pattern = (
        r'Error: No available formula with the name "([^"]+)"\.(?: Did you mean .+\?)?'
        if kind == "formula"
        else r"Error: Cask '([^']+)' is unavailable(?:\.|: No Cask with this name exists\.)"
    )
    match = re.fullmatch(pattern, first)
    if not match or match[1] not in names:
        return None
    tap = match[1].rpartition("/")[0]
    if kind == "cask" and not rest and ": No Cask with this name exists." not in first:
        return None
    if rest and rest != [
        f"This command requires the tap {tap}.",
        "If you trust this tap, tap it explicitly and then try again:",
        f"  brew tap {tap}",
    ]:
        return None
    return match[1]


def _probe_brew_kind(
    nodes: Sequence[Node],
    kind: str,
    *,
    root: Path,
    env: Mapping[str, str],
) -> dict[str, str]:
    names: dict[str, list[Node]] = {}
    for node in nodes:
        names.setdefault(node.fields[kind].lower(), []).append(node)
    missing = {}
    while names:
        result = run_probe(
            ["brew", "info", "--json=v2", f"--{kind}", *names],
            root=root,
            env=env,
            allowed=(0, 1),
        )
        if result.returncode == 0:
            info = _json(result.stdout, f"Brew {kind} info")
            key = "formulae" if kind == "formula" else "casks"
            if (
                not isinstance(info, dict)
                or not isinstance(info.get(key), list)
                or not info[key]
            ):
                raise ProbeError(
                    f"Brew {kind} info: unexpected response for {', '.join(names)}"
                )
            # All named entries are resolved by Homebrew before it emits JSON.
            break
        name = (
            _brew_absence(result.stderr, kind, names)
            if result.stderr.strip() and not result.stdout.strip()
            else None
        )
        if name is None:
            raise _failure(f"Brew {kind} info", result)
        entries = names.pop(name)
        tap, _, package = name.rpartition("/")
        if tap:
            if tap.count("/") != 1:
                raise _failure(f"Brew {kind} {name!r}", result)
            # For the core/cask API, Brew can recommend tapping even for an
            # ordinary miss. Check the unqualified name without contacting Git.
            official = "homebrew/core" if kind == "formula" else "homebrew/cask"
            if tap == official and not env.get("HOMEBREW_NO_INSTALL_FROM_API"):
                unqualified = run_probe(
                    ["brew", "info", "--json=v2", f"--{kind}", package],
                    root=root,
                    env=env,
                    allowed=(0, 1),
                )
                if (
                    unqualified.returncode == 0
                    or unqualified.stdout.strip()
                    or not _brew_absence(unqualified.stderr, kind, {package: entries})
                ):
                    raise ProbeError(
                        f"Brew {kind} {name!r}: qualified and unqualified queries do not agree"
                    )
            elif not _tap_info(tap, root=root, env=env)[
                "installed"
            ] and _remote_brew_package(tap, package, kind, root=root, env=env):
                continue
        missing.update(
            (node.id, f"Brew {kind} {name!r} was not found") for node in entries
        )
    return missing


def probe_brew(
    nodes: Sequence[Node], *, root: Path, env: Mapping[str, str]
) -> dict[str, str]:
    """Check Brew directives without installing or registering a tap."""
    brew_env = {
        **env,
        "HOMEBREW_NO_AUTO_UPDATE": "1",
        "HOMEBREW_NO_COLOR": "1",
        "HOMEBREW_NO_ENV_HINTS": "1",
        "GIT_TERMINAL_PROMPT": "0",
    }
    for node in nodes:
        if "tap" in node.fields:
            _probe_tap(node, root=root, env=brew_env)
    missing = {}
    for kind in ("formula", "cask"):
        missing.update(
            _probe_brew_kind(
                [node for node in nodes if kind in node.fields],
                kind,
                root=root,
                env=brew_env,
            )
        )
    missing.update(
        probe_uv([node for node in nodes if "uv" in node.fields], root=root, env=env)
    )
    return missing


def probe_bun(
    nodes: Sequence[Node], *, root: Path, env: Mapping[str, str]
) -> dict[str, str]:
    """Check requested selectors in Bun's configured global registry context."""
    missing = {}
    for node in nodes:
        if _has_executable(node, env):
            continue
        request = node.fields["package"]
        result = run_probe(
            ["bun", "info", "--global", "--json", request, "version"],
            root=root,
            env=env,
            allowed=(0, 1),
        )
        if result.returncode:
            output = "\n".join(
                text.strip() for text in (result.stderr, result.stdout) if text.strip()
            )
            name, explicit, selector = request[1:].partition("@")
            package = request[0] + name
            selector = selector if explicit else "latest"
            requested = re.escape(f"{package}@{selector}")
            if re.fullmatch(
                rf"404 Not Found: \S+\s+- '{requested}' does not exist in this registry",
                output,
            ):
                missing[node.id] = (
                    f"Bun package {package!r} was not found in the registry"
                )
                continue
            if explicit and output.startswith("{"):
                info = _json(output, f"Bun package {request!r}")
                if (
                    isinstance(info, dict)
                    and info.get("version") == request
                    and info.get("error")
                    in {"No matching version found", "Dist-tag not found"}
                ):
                    missing[node.id] = (
                        f"Bun registry has no version matching {request!r}"
                    )
                    continue
            raise _failure(f"Bun package {request!r}", result)
        version = _json(result.stdout, f"Bun package {request!r}")
        if not isinstance(version, str) or not version:
            raise ProbeError(
                f"Bun package {request!r}: missing version in registry response"
            )
        if "minimum_release_age" in node.fields:
            # Metadata lookup alone cannot prove the age policy. Resolve in a
            # throwaway global directory, with no lifecycle scripts or links.
            with tempfile.TemporaryDirectory(prefix="dotfiles-bun-probe-") as directory:
                isolated = {
                    **env,
                    "BUN_INSTALL_GLOBAL_DIR": directory,
                    "BUN_INSTALL_BIN": directory,
                }
                run_probe(
                    [
                        "bun",
                        "install",
                        "--global",
                        request,
                        "--dry-run",
                        "--ignore-scripts",
                        "--minimum-release-age",
                        str(node.fields["minimum_release_age"]),
                    ],
                    root=root,
                    env=isolated,
                )
    return missing


_UV_NAMED = re.compile(
    r"([a-zA-Z0-9][a-zA-Z0-9._-]*)(?:\[[a-zA-Z0-9_,.-]+\])?(?:==([^*,;]+))?"
)


def _uv_absence(request: str, output: str, *, python: str | None = None) -> bool:
    match = _UV_NAMED.fullmatch(request)
    if not match:
        return False
    name = re.escape(re.sub(r"[-_.]+", "-", match[1]).lower())
    root_requirement = rf"{name}(?:\[[\w,.-]+\])?"
    missing = rf"{name}(?:\[[\w,.-]+\])? was not found in the package registry"
    if match[2]:
        version = re.escape(match[2])
        root_requirement += rf"\s*==\s*{version}"
        missing = rf"(?:{missing}|there is no version of {root_requirement})"
    # uv prints this direct-root proof in plain or wrapped Unicode diagnostics.
    # Do not accept additional hints (notably index authentication warnings),
    # transitive resolver proofs, or unavailable Python/platform messages.
    if python:
        # `uv lock --script` can resolve a different target Python using the
        # current interpreter. Remove only its known, intentional warning.
        output = re.sub(
            r"\Awarning: The requested interpreter resolved to Python [^,\n]+, "
            rf"which is incompatible with the script's Python requirement: `=={re.escape(python)}\.\*`\n",
            "",
            output,
        )
    diagnostic = " ".join(output.replace("╰─▶", "cause:").split())
    return bool(
        re.fullmatch(
            rf"(?:error: )?(?:× )?No solution found when resolving dependencies\s*:?\s*"
            rf"cause: Because {missing} and you require {root_requirement}, "
            r"we can conclude that your requirements are unsatisfiable\.",
            diagnostic,
        )
    )


def _uv_pip_config(root: Path, env: Mapping[str, str]) -> bool:
    """Check for a pip-only config, which must not change the tool's indexes."""
    explicit = env.get("UV_CONFIG_FILE")
    if explicit:
        configs = [root / explicit]
    elif env.get("UV_NO_CONFIG") in {"1", "true"}:
        return False
    else:
        home = Path(env.get("HOME", str(Path.home())))
        user_dir = Path(env.get("XDG_CONFIG_HOME") or home / ".config")
        system_dirs = (env.get("XDG_CONFIG_DIRS") or "/etc/xdg").split(os.pathsep)
        configs = [
            directory / "uv/uv.toml"
            for directory in (user_dir, *map(Path, system_dirs), Path("/etc"))
        ]
    for config in configs:
        try:
            with config.open("rb") as file:
                if tomllib.load(file).get("pip"):
                    return True
        except FileNotFoundError:
            continue
        except (OSError, ValueError) as error:
            raise ProbeError(f"uv: cannot read {config}: {error}") from error
    return False


def probe_uv(
    nodes: Sequence[Node], *, root: Path, env: Mapping[str, str]
) -> dict[str, str]:
    """Resolve uv tools against the real user/system config and index environment."""
    unresolved = [node for node in nodes if not _has_executable(node, env)]
    if not unresolved:
        return {}
    missing = {}
    use_lock = _uv_pip_config(root, env)
    with tempfile.TemporaryDirectory(prefix="dotfiles-uv-probe-") as directory:
        project = Path(directory)
        # uv tool ignores repository-local config. An empty config stops pip
        # compile (and lock) looking through ancestors while preserving the
        # user/system configuration and environment, including custom indexes.
        (project / "uv.toml").touch()
        for node in unresolved:
            request = node.fields.get("uv") or node.fields["package"]
            python = node.fields.get("python")
            options = [
                "--project",
                directory,
                "--no-build",
                "--no-python-downloads",
                "--color",
                "never",
            ]
            if use_lock:
                # The pip section can override global indexes. Use uv's other
                # non-installing resolver rather than consulting those indexes.
                script = project / "probe.py"
                version = f"{sys.version_info.major}.{sys.version_info.minor}"
                marker = f"=={python}.*" if python else f">={version}"
                script.write_text(
                    f'# /// script\n# requires-python = "{marker}"\n# dependencies = [{json.dumps(request)}]\n# ///\n',
                    encoding="utf-8",
                )
                command = ["uv", "lock", "--dry-run", "--script", str(script), *options]
                if python:
                    command.extend(["--python", sys.executable])
            else:
                requirement = project / "requirement.in"
                requirement.write_text(f"{request}\n", encoding="utf-8")
                command = ["uv", "pip", "compile", "--no-deps", "--no-header", *options]
                if python:
                    # Target the selected Python's markers without requiring
                    # that uv has already downloaded that interpreter.
                    command.extend(
                        ["--python-version", python, "--python", sys.executable]
                    )
                command.append(str(requirement))
            result = run_probe(command, root=root, env=env, allowed=(0, 1))
            if result.returncode:
                if not result.stdout.strip() and _uv_absence(
                    request, result.stderr, python=python if use_lock else None
                ):
                    missing[node.id] = (
                        f"uv request {request!r} was not found in the configured package registry"
                    )
                else:
                    raise _failure(f"uv request {request!r}", result)
    return missing
