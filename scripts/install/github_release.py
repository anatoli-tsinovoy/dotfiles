"""Install one executable from a digest-verified GitHub release asset."""

import hashlib
import json
import re
import shutil
import ssl
import tarfile
import tempfile
import zlib
from collections.abc import Mapping
from dataclasses import dataclass
from http.client import HTTPException
from pathlib import Path
from typing import BinaryIO, Literal, TypeGuard, cast, overload
from urllib.error import HTTPError
from urllib.parse import quote, unquote, urlsplit
from urllib.request import HTTPRedirectHandler, HTTPSHandler, Request, build_opener


class GitHubError(RuntimeError):
    """Release metadata, transport, integrity, or installation failed."""


class GitHubUnavailable(GitHubError):
    """The public repository has no latest stable release or no matching asset."""


@dataclass(frozen=True)
class ReleaseAsset:
    repo: str
    tag: str
    name: str
    member: str
    digest: str
    url: str


_ARCHIVE_SUFFIX = ".tar.gz"
_ASSET_HOSTS = frozenset(
    {
        "release-assets.githubusercontent.com",
        "objects.githubusercontent.com",
        "github-releases.githubusercontent.com",
    }
)
_TIMEOUT = 30
_CHUNK_SIZE = 1024 * 1024


class _Redirects(HTTPRedirectHandler):
    def __init__(self, hosts: frozenset[str]):
        self.hosts = hosts

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        target = urlsplit(newurl)
        if target.scheme != "https" or target.netloc not in self.hosts:
            fp.close()
            raise GitHubError("Unexpected redirect from an official GitHub endpoint")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _opener(redirect_hosts: frozenset[str] = frozenset()):
    return build_opener(
        HTTPSHandler(context=ssl.create_default_context()), _Redirects(redirect_hosts)
    )


@overload
def _api_json(opener, url: str, *, allow_missing: Literal[False] = False) -> dict: ...


@overload
def _api_json(opener, url: str, *, allow_missing: Literal[True]) -> dict | None: ...


def _api_json(opener, url: str, *, allow_missing: bool = False) -> dict | None:
    request = Request(
        url,
        headers={
            "Accept": "application/vnd.github+json",
            "User-Agent": "dotfiles-installer",
            "X-GitHub-Api-Version": "2022-11-28",
        },
    )
    try:
        with opener.open(request, timeout=_TIMEOUT) as response:
            if response.status != 200:
                raise GitHubError(
                    f"GitHub API {url}: unexpected HTTP {response.status}"
                )
            payload = json.load(response)
    except HTTPError as error:
        with error:
            if allow_missing and error.code == 404:
                return None
            raise GitHubError(
                f"GitHub API {url}: HTTP {error.code} {error.reason}"
            ) from error
    except (OSError, HTTPException, ValueError) as error:
        raise GitHubError(f"GitHub API {url}: {error}") from error
    if not isinstance(payload, dict):
        raise GitHubError(f"GitHub API {url}: expected JSON object")
    return payload


def _relative(path: object) -> TypeGuard[str]:
    return (
        isinstance(path, str)
        and not re.search(r"[\\\x00-\x1f\x7f]", path)
        and all(part not in ("", ".", "..") for part in path.split("/"))
    )


def _render(template: str, values: Mapping[str, str]) -> str:
    def substitute(match: re.Match[str]) -> str:
        key = match[1]
        if key not in values:
            raise GitHubError(f"Unsupported GitHub template placeholder: {match[0]}")
        return values[key]

    rendered = re.sub(r"\{([^{}]+)\}", substitute, template)
    if "{" in rendered or "}" in rendered:
        raise GitHubError(f"Malformed GitHub template: {template!r}")
    return rendered


def _download_url(repo: str, tag: str, name: str, upstream: object) -> str:
    repo_prefix = f"/{repo}/"
    asset_path = f"releases/download/{tag}/{name}"
    if isinstance(upstream, str):
        try:
            target = urlsplit(upstream)
            path = unquote(target.path, errors="strict")
            if (
                target.scheme == "https"
                and target.netloc == "github.com"
                and not target.query
                and not target.fragment
                and path[: len(repo_prefix)].lower() == repo_prefix.lower()
                and path[len(repo_prefix) :] == asset_path
            ):
                return f"https://github.com{quote(path, safe='/')}"
        except ValueError:
            pass
    raise GitHubError(f"Unexpected download URL for {repo} {tag} asset {name!r}")


def resolve_release(fields: Mapping) -> ReleaseAsset:
    repo = fields["repo"]
    if not (_relative(repo) and re.fullmatch(r"[A-Za-z0-9-]+/[A-Za-z0-9_.-]+", repo)):
        raise GitHubError(f"Invalid GitHub repository: {repo!r}")

    endpoint = f"https://api.github.com/repos/{repo}"
    try:
        opener = _opener()
    except OSError as error:
        raise GitHubError(f"Could not initialize GitHub TLS: {error}") from error
    release = _api_json(opener, f"{endpoint}/releases/latest", allow_missing=True)
    if release is None:
        # GitHub also uses 404 for missing/private repositories. That is not
        # evidence that a known public repository has no stable release.
        info = _api_json(opener, endpoint)
        full_name = info.get("full_name")
        if (
            not isinstance(full_name, str)
            or full_name.casefold() != repo.casefold()
            or info.get("private") is not False
        ):
            raise GitHubError(f"Could not confirm public GitHub repository {repo}")
        raise GitHubUnavailable(f"No latest stable GitHub release for {repo}")

    tag = release.get("tag_name")
    if (
        not _relative(tag)
        or release.get("draft") is not False
        or release.get("prerelease") is not False
    ):
        raise GitHubError(f"Invalid latest stable GitHub release metadata for {repo}")
    values = {"tag": tag, "version": tag.removeprefix("v")}
    name = _render(fields["asset"], values)
    if (
        not _relative(name)
        or "/" in name
        or not name.endswith(_ARCHIVE_SUFFIX)
        or name == _ARCHIVE_SUFFIX
    ):
        raise GitHubError(f"Invalid GitHub tar.gz asset name: {name!r}")
    values["asset_stem"] = name.removesuffix(_ARCHIVE_SUFFIX)
    member = _render(fields["member"], values).removeprefix("./")
    if not _relative(member):
        raise GitHubError(f"Invalid GitHub archive member: {member!r}")

    assets = release.get("assets")
    if not isinstance(assets, list) or any(
        not isinstance(asset, dict)
        or not isinstance(asset.get("name"), str)
        or not asset["name"]
        for asset in assets
    ):
        raise GitHubError(f"Invalid GitHub asset metadata for {repo} {tag}")
    matches = [asset for asset in assets if asset["name"] == name]
    if not matches:
        raise GitHubUnavailable(f"No GitHub asset {name!r} for {repo} {tag}")
    if len(matches) != 1:
        raise GitHubError(f"Ambiguous GitHub asset {name!r} for {repo} {tag}")

    selected = matches[0]
    digest = selected.get("digest")
    if not isinstance(digest, str) or not re.fullmatch(
        r"sha256:[0-9a-fA-F]{64}", digest
    ):
        raise GitHubError(f"No valid published SHA-256 for {repo} {tag} asset {name!r}")
    url = _download_url(repo, tag, name, selected.get("browser_download_url"))
    return ReleaseAsset(
        repo, tag, name, member, digest.removeprefix("sha256:").lower(), url
    )


def _download(asset: ReleaseAsset, target) -> None:
    digest = hashlib.sha256()
    request = Request(asset.url, headers={"User-Agent": "dotfiles-installer"})
    try:
        with _opener(_ASSET_HOSTS).open(request, timeout=_TIMEOUT) as response:
            if response.status != 200:
                raise GitHubError(
                    f"Unexpected HTTP {response.status} downloading {asset.name!r}"
                )
            while chunk := response.read(_CHUNK_SIZE):
                digest.update(chunk)
                target.write(chunk)
    except HTTPError as error:
        with error:
            raise GitHubError(
                f"Download failed for {asset.name!r}: HTTP {error.code} {error.reason}"
            ) from error
    if digest.hexdigest() != asset.digest:
        raise GitHubError(
            f"SHA-256 mismatch for {asset.repo} {asset.tag} asset {asset.name!r}"
        )


def _copy_member(download, member: str, staged: Path) -> None:
    found = False
    with tarfile.open(fileobj=download, mode="r|gz") as archive:
        for entry in archive:
            if entry.name.removeprefix("./") != member:
                continue
            if found:
                raise GitHubError(f"Ambiguous archive member {member!r}")
            if (
                entry.type not in (tarfile.REGTYPE, tarfile.AREGTYPE)
                or entry.issparse()
            ):
                raise GitHubError(f"Archive member {member!r} is not a regular file")
            # extractfile returns a stream for normal, non-sparse file entries.
            with (
                cast(BinaryIO, archive.extractfile(entry)) as source,
                staged.open("wb") as dest,
            ):
                shutil.copyfileobj(source, dest)
            found = True
    if not found:
        raise GitHubError(f"Missing archive member {member!r}")


def install_release(asset: ReleaseAsset, executable: str, bin_dir: Path) -> None:
    if not _relative(executable) or "/" in executable:
        raise GitHubError(f"Invalid GitHub executable name: {executable!r}")
    try:
        with tempfile.TemporaryFile() as download:
            _download(asset, download)
            download.seek(0)
            bin_dir.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(prefix=".github-", dir=bin_dir) as staging:
                staged = Path(staging) / "binary"
                _copy_member(download, asset.member, staged)
                staged.chmod(0o755)
                staged.replace(bin_dir / executable)
    except (
        OSError,
        HTTPException,
        ValueError,
        tarfile.TarError,
        EOFError,
        zlib.error,
    ) as error:
        raise GitHubError(
            f"Could not install {asset.repo} {asset.tag} asset {asset.name!r}: {error}"
        ) from error
