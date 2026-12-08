"""Strict, side-effect-free loader and dependency scheduler for install catalogs."""

from __future__ import annotations

import re
import tomllib
from collections.abc import Iterable
from dataclasses import dataclass, replace
from graphlib import CycleError, TopologicalSorter
from pathlib import Path
from typing import Any


TARGETS = ("macos", "debian", "ubuntu", "termux", "fedora", "amzn", "arch")
UBUNTU_USER_TARGET = "ubuntu-user"
_CATALOG_TARGETS = {*TARGETS, UBUNTU_USER_TARGET}


class CatalogError(ValueError):
    """The install catalog is invalid or cannot be planned for a target."""


@dataclass(frozen=True)
class Node:
    id: str
    via: str
    fields: dict[str, Any]
    needs: tuple[str, ...]
    fallback: Node | None = None


def normalize_arch(value: str) -> str:
    return {"aarch64": "arm64", "amd64": "x86_64"}.get(value, value)


_ID = r"[A-Za-z0-9][A-Za-z0-9_.-]*"
_EXECUTABLE = r"[A-Za-z0-9][A-Za-z0-9._+-]*"
_NATIVE_NAME = r"[A-Za-z0-9][A-Za-z0-9+._:-]*"
_PACMAN_NAME = r"[A-Za-z0-9][A-Za-z0-9@._+-]*"
_BREW_NAME = r"[A-Za-z0-9][A-Za-z0-9._+@-]*(?:/[A-Za-z0-9][A-Za-z0-9._+@-]*){0,2}"
_TAP = r"[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*"
_BUN_PACKAGE = r"(?:@[a-zA-Z0-9][a-zA-Z0-9._-]*/)?[a-zA-Z0-9][a-zA-Z0-9._-]*(?:@[a-zA-Z0-9][a-zA-Z0-9._+-]*)?"
_UV_PACKAGE = r"[A-Za-z0-9][A-Za-z0-9._-]*(?:\[[A-Za-z0-9._-]+(?:,[A-Za-z0-9._-]+)*\])?"
_GITHUB_REPO = (
    r"[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}/[A-Za-z0-9._-]{1,100}"
)
_BREW_TYPES = {
    "tap": _TAP,
    "formula": _BREW_NAME,
    "cask": _BREW_NAME,
    "uv": _UV_PACKAGE,
}
_SELECTORS = {"on", "arch", "container", "needs"}
_ARCHES = {"arm64", "x86_64"}
_NATIVE = {"apt", "pkg", "dnf", "pacman"}
_USER_PROVIDERS = {"system", "github", "uv", "bun", "shell-script", "bash-step"}
_PROVIDER_FIELDS = {
    **{via: {"package"} for via in _NATIVE},
    "aur": {"package", "base"},
    "brew": _BREW_TYPES.keys() | {"url", "trusted"},
    "uv": {"package", "python", "executable"},
    "bun": {"package", "executable", "minimum_release_age", "ignore_scripts"},
    "github": {"repo", "asset", "member", "executable"},
    "shell-script": {"file", "function"},
    "system": {"executable"},
}


def _text(value: Any, where: str, pattern: str | None = None) -> str:
    if (
        not isinstance(value, str)
        or not value.strip()
        or not value.isprintable()
        or (pattern is not None and not re.fullmatch(pattern, value))
    ):
        raise CatalogError(f"{where}: invalid value {value!r}")
    return value


def _list(value: Any, where: str, choices: set[str] | None = None) -> tuple[str, ...]:
    if not isinstance(value, list) or not value:
        raise CatalogError(f"{where}: expected a non-empty array of strings")
    items = tuple(_text(item, where) for item in value)
    if len(set(items)) != len(items):
        raise CatalogError(f"{where}: duplicate values")
    if choices is not None and (unknown := set(items) - choices):
        raise CatalogError(f"{where}: unknown value(s): {', '.join(sorted(unknown))}")
    return items


def _bool(spec: dict[str, Any], key: str, where: str) -> bool:
    if type(spec[key]) is not bool:
        raise CatalogError(f"{where}.{key}: expected a boolean")
    return spec[key]


def _read_manifest(root: Path, filename: str, section: str) -> dict[str, list[Any]]:
    path = root / filename
    try:
        with path.open("rb") as stream:
            data = tomllib.load(stream)
    except (OSError, ValueError) as error:
        raise CatalogError(f"{path}: {error}") from error
    entries = data.get(section)
    if data.keys() != {section} or not isinstance(entries, dict) or not entries:
        raise CatalogError(f"{path}: expected only a non-empty [{section}] table")
    for package_id, variants in entries.items():
        _text(package_id, f"{section} ID", _ID)
        if not isinstance(variants, list) or not variants:
            raise CatalogError(
                f"{section}.{package_id}: expected a non-empty array of variants"
            )
    return entries


def _bash_fields(root: Path, spec: dict[str, Any], where: str) -> dict[str, str]:
    path = _text(spec.get("file"), f"{where}.file")
    relative = Path(path)
    if relative.is_absolute() or ".." in relative.parts:
        raise CatalogError(f"{where}.file: expected a repository-relative path")
    try:
        resolved = (root / relative).resolve(strict=True)
    except (OSError, RuntimeError) as error:
        raise CatalogError(f"{where}.file: cannot resolve {path!r}") from error
    if not resolved.is_relative_to(root) or not resolved.is_file():
        raise CatalogError(f"{where}.file: not a file inside the checkout: {path!r}")
    function = _text(
        spec.get("function"), f"{where}.function", r"[A-Za-z_][A-Za-z0-9_]*"
    )
    return {"file": path, "function": function}


def _github_asset(value: Any, where: str) -> str:
    template = _text(value, where)
    sample = re.sub(r"\{(?:version|tag)\}", "x", template)
    if not re.fullmatch(r"[A-Za-z0-9._+-]+\.tar\.gz", sample):
        raise CatalogError(f"{where}: expected an exact .tar.gz filename or template")
    return template


def _github_fields(
    spec: dict[str, Any],
    where: str,
    eligible_arches: set[str],
    selected_arch: str | None,
) -> dict[str, str]:
    repo = _text(spec.get("repo"), f"{where}.repo", _GITHUB_REPO)
    if repo.split("/", 1)[1] in {".", ".."}:
        raise CatalogError(f"{where}.repo: expected a GitHub owner/repository")
    member = _text(spec.get("member"), f"{where}.member")
    sample = re.sub(r"\{(?:version|tag|asset_stem)\}", "x", member).removeprefix("./")
    if re.search(r"[{}\\:]", sample) or any(
        part in {"", ".", ".."} for part in sample.split("/")
    ):
        raise CatalogError(
            f"{where}.member: expected a safe relative file name or template"
        )
    fields = {
        "repo": repo,
        "member": member,
        "executable": _text(spec.get("executable"), f"{where}.executable", _EXECUTABLE),
    }
    asset = spec.get("asset")
    if isinstance(asset, dict):
        if not asset or asset.keys() != eligible_arches:
            raise CatalogError(
                f"{where}.asset: architecture keys must match the eligible variant "
                f"architectures ({', '.join(sorted(eligible_arches))})"
            )
        for key, template in asset.items():
            _github_asset(template, f"{where}.asset.{key}")
        if selected_arch is not None:
            if selected_arch not in asset:
                raise CatalogError(
                    f"{where}.asset: no asset for architecture {selected_arch!r}"
                )
            fields["asset"] = asset[selected_arch]
    else:
        fields["asset"] = _github_asset(asset, f"{where}.asset")
    return fields


def _check_user_provider(via: str, targets: tuple[str, ...], where: str) -> None:
    if UBUNTU_USER_TARGET in targets and via not in _USER_PROVIDERS:
        raise CatalogError(
            f"{where}.via: provider {via!r} is not allowed in Ubuntu user scope"
        )


def _check_aur(targets: tuple[str, ...], needs: tuple[str, ...], where: str) -> None:
    if targets != ("arch",):
        raise CatalogError(f"{where}.on: AUR variants must target only Arch")
    if "arch-base-devel" not in needs or "git" not in needs:
        raise CatalogError(
            f"{where}.needs: AUR variants require arch-base-devel and git"
        )


def _installer_fields(
    via: str,
    root: Path,
    spec: dict[str, Any],
    where: str,
    *,
    eligible_arches: set[str],
    selected_arch: str | None,
) -> dict[str, Any]:
    if via in {"shell-script", "bash-step"}:
        return _bash_fields(root, spec, where)
    if via == "github":
        return _github_fields(spec, where, eligible_arches, selected_arch)
    fields: dict[str, Any] = {}
    if via == "aur":
        package = _text(spec.get("package"), f"{where}.package", _PACMAN_NAME)
        if package.endswith("-"):
            raise CatalogError(f"{where}.package: trailing '-' is not a package name")
        fields["package"] = package
        if "base" in spec:
            base = _text(spec["base"], f"{where}.base", _PACMAN_NAME)
            if base.endswith("-") or base == package:
                raise CatalogError(
                    f"{where}.base: expected the distinct PKGBUILD base of a split package"
                )
            fields["base"] = base
        return fields
    if via == "brew":
        names = spec.keys() & _BREW_TYPES.keys()
        if len(names) != 1:
            raise CatalogError(
                f"{where}: Brew requires exactly one of formula, cask, tap, or uv"
            )
        (kind,) = names
        fields[kind] = _text(spec[kind], f"{where}.{kind}", _BREW_TYPES[kind])
        if "url" in spec and kind != "tap":
            raise CatalogError(f"{where}: only a Brew tap can have url")
        if "trusted" in spec:
            if kind not in {"tap", "formula"}:
                raise CatalogError(
                    f"{where}: only a Brew tap or fully qualified formula can have trusted"
                )
            fields["trusted"] = _bool(spec, "trusted", where)
            if kind == "formula" and len(fields[kind].split("/")) != 3:
                raise CatalogError(
                    f"{where}.formula: trusted requires a fully qualified formula"
                )
        if "url" in spec:
            fields["url"] = _text(spec["url"], f"{where}.url", r"https://[^\s]+")
        return fields
    if via == "system" or "executable" in spec:
        fields["executable"] = _text(
            spec.get("executable"), f"{where}.executable", _EXECUTABLE
        )
    if via != "system":
        pattern = (
            _NATIVE_NAME
            if via in _NATIVE
            else r"[A-Za-z0-9][^\s]*"
            if via == "uv"
            else _BUN_PACKAGE
        )
        package = _text(spec.get("package"), f"{where}.package", pattern)
        if via in _NATIVE and package.endswith("-"):
            raise CatalogError(
                f"{where}.package: trailing '-' is not an install request"
            )
        fields["package"] = package
    if via == "bun":
        if "minimum_release_age" in spec:
            age = spec["minimum_release_age"]
            if type(age) is not int or age <= 0:
                raise CatalogError(
                    f"{where}.minimum_release_age: expected a positive integer"
                )
            fields["minimum_release_age"] = age
        if "ignore_scripts" in spec:
            fields["ignore_scripts"] = _bool(spec, "ignore_scripts", where)
    if "python" in spec:
        fields["python"] = _text(
            spec["python"], f"{where}.python", r"[0-9]+(?:\.[0-9]+)*"
        )
    return fields


def _fallback_fields(
    root: Path,
    value: Any,
    node_id: str,
    where: str,
    *,
    all_ids: set[str],
    targets: tuple[str, ...],
    primary_arches: set[str],
    primary_needs: tuple[str, ...],
    selected_arch: str | None,
) -> Node | None:
    if not isinstance(value, dict):
        raise CatalogError(f"{where}: expected a table")
    via = _text(value.get("via"), f"{where}.via")
    if via not in _PROVIDER_FIELDS:
        raise CatalogError(f"{where}: unknown fallback provider {via!r}")
    _check_user_provider(via, targets, where)
    allowed = {"via", "arch", "needs"} | _PROVIDER_FIELDS[via]
    if unknown := value.keys() - allowed:
        raise CatalogError(f"{where}: unknown fields: {', '.join(sorted(unknown))}")
    arches = _list(value["arch"], f"{where}.arch", _ARCHES) if "arch" in value else None
    needs = _list(value["needs"], f"{where}.needs", all_ids) if "needs" in value else ()
    needs = tuple(dict.fromkeys((*primary_needs, *needs)))
    if via == "aur":
        _check_aur(targets, needs, where)
    if arches is not None and selected_arch not in arches:
        selected_arch = None
    fields = _installer_fields(
        via,
        root,
        value,
        where,
        eligible_arches=primary_arches.intersection(arches)
        if arches
        else primary_arches,
        selected_arch=selected_arch,
    )
    if selected_arch is None:
        return None
    return Node(node_id, via, fields, needs)


def _select(
    root: Path,
    packages: dict[str, list[Any]],
    steps: dict[str, list[Any]],
    target: str,
    arch: str,
    container: bool,
) -> dict[str, Node]:
    if duplicates := packages.keys() & steps.keys():
        raise CatalogError(
            f"IDs used by both packages and steps: {', '.join(sorted(duplicates))}"
        )
    all_ids = packages.keys() | steps.keys()
    selected: dict[str, Node] = {}
    after_packages: set[str] = set()
    facts = f"target={target}, arch={arch}, container={container}"
    for section, entries in (("packages", packages), ("steps", steps)):
        is_step = section == "steps"
        for node_id, variants in entries.items():
            for index, spec in enumerate(variants, start=1):
                where = f"{section}.{node_id} variant {index}"
                if not isinstance(spec, dict):
                    raise CatalogError(f"{where}: expected a table")
                if is_step:
                    via = "bash-step"
                    allowed = _SELECTORS | {"file", "function", "after_packages"}
                else:
                    via = _text(spec.get("via"), f"{where}.via")
                    if via not in _PROVIDER_FIELDS:
                        raise CatalogError(f"{where}: unknown provider {via!r}")
                    allowed = _SELECTORS | {"via"} | _PROVIDER_FIELDS[via]
                    if via != "shell-script":
                        allowed.add("fallback")
                if unknown := spec.keys() - allowed:
                    raise CatalogError(
                        f"{where}: unknown fields: {', '.join(sorted(unknown))}"
                    )
                targets = _list(spec.get("on"), f"{where}.on", _CATALOG_TARGETS)
                _check_user_provider(via, targets, where)
                arches = (
                    _list(spec["arch"], f"{where}.arch", _ARCHES)
                    if "arch" in spec
                    else None
                )
                scope = _bool(spec, "container", where) if "container" in spec else None
                after = "after_packages" in spec and _bool(
                    spec, "after_packages", where
                )
                needs = (
                    _list(spec["needs"], f"{where}.needs", all_ids)
                    if "needs" in spec
                    else ()
                )
                if via == "aur":
                    _check_aur(targets, needs, where)
                selected_arch = (
                    arch
                    if target in targets
                    and (arches is None or arch in arches)
                    and (scope is None or scope == container)
                    else None
                )
                eligible_arches = set(arches) if arches else _ARCHES
                fields = _installer_fields(
                    via,
                    root,
                    spec,
                    where,
                    eligible_arches=eligible_arches,
                    selected_arch=selected_arch,
                )
                fallback = (
                    _fallback_fields(
                        root,
                        spec["fallback"],
                        node_id,
                        f"{where}.fallback",
                        all_ids=all_ids,
                        targets=targets,
                        primary_arches=eligible_arches,
                        primary_needs=needs,
                        selected_arch=selected_arch,
                    )
                    if "fallback" in spec
                    else None
                )
                if selected_arch is None:
                    continue
                if node_id in selected:
                    raise CatalogError(
                        f"{where}: multiple variants selected for {facts}"
                    )
                selected[node_id] = Node(node_id, via, fields, needs, fallback)
                if after:
                    after_packages.add(node_id)

    package_ids = sorted(packages.keys() & selected.keys())
    for node_id, node in tuple(selected.items()):
        needs = (
            tuple(dict.fromkeys((*node.needs, *package_ids)))
            if node_id in after_packages
            else node.needs
        )
        if missing := set(needs) - selected.keys():
            raise CatalogError(
                f"{node_id}: dependencies not selected for {facts}: "
                f"{', '.join(sorted(missing))}"
            )
        if node.fallback is not None and (
            missing := set(node.fallback.needs) - selected.keys()
        ):
            raise CatalogError(
                f"{node_id} fallback: dependencies not selected for {facts}: "
                f"{', '.join(sorted(missing))}"
            )
        if node_id in after_packages:
            selected[node_id] = replace(node, needs=needs)
    return selected


def _ready_order(node: Node) -> tuple[int, str, int, str]:
    priority = {
        "system": 0,
        "brew": 1,
        "aur": 3,
        "github": 4,
        "shell-script": 4,
        "bash-step": 5,
    }.get(node.via, 2)
    # Adjacent ready nodes of the same native provider can share a transaction.
    brew_kind = next(
        (index for index, kind in enumerate(_BREW_TYPES) if kind in node.fields),
        len(_BREW_TYPES),
    )
    return priority, node.via, brew_kind, node.id


def _prepare_graph(nodes: Iterable[Node]) -> tuple[dict[str, Node], TopologicalSorter]:
    selected: dict[str, Node] = {}
    for node in nodes:
        if node.id in selected:
            raise CatalogError(f"duplicate node ID {node.id!r}")
        selected[node.id] = node
    for node in selected.values():
        if missing := set(node.needs) - selected.keys():
            raise CatalogError(
                f"{node.id}: dependencies not selected: {', '.join(sorted(missing))}"
            )
    graph = TopologicalSorter(
        {node_id: selected[node_id].needs for node_id in sorted(selected)}
    )
    try:
        graph.prepare()
    except CycleError as error:
        raise CatalogError(f"dependency cycle: {' -> '.join(error.args[1])}") from error
    return selected, graph


def order_plan(nodes: Iterable[Node]) -> list[Node]:
    """Return a stable topological order for nodes and their effective needs."""
    selected, graph = _prepare_graph(nodes)
    plan: list[Node] = []
    while graph.is_active():
        ready = sorted(
            graph.get_ready(), key=lambda node_id: _ready_order(selected[node_id])
        )
        plan.extend(selected[node_id] for node_id in ready)
        graph.done(*ready)
    return plan


def load_plan(root: Path, target: str, arch: str, container: bool) -> list[Node]:
    """Validate both manifests and return a stable topological order for this host."""
    if target not in _CATALOG_TARGETS:
        raise CatalogError(f"unsupported target {target!r}")
    root = root.resolve()
    arch = normalize_arch(_text(arch, "architecture", _ID))
    if target == UBUNTU_USER_TARGET and arch not in _ARCHES:
        raise CatalogError("Ubuntu user scope supports only arm64 and x86_64")
    packages = _read_manifest(root, "packages.toml", "packages")
    steps = _read_manifest(root, "scripts/install/configure.toml", "steps")
    selected = _select(root, packages, steps, target, arch, container)
    # Check the union graph so every possible subset of fallback edges is safe.
    if any(node.fallback is not None for node in selected.values()):
        _prepare_graph(node.fallback or node for node in selected.values())
    return order_plan(selected.values())
