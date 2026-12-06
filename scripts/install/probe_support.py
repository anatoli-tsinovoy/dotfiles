"""Run non-installing package availability checks with stable diagnostics."""

from __future__ import annotations

import shlex
import subprocess
from collections.abc import Mapping, Sequence
from pathlib import Path


class ProbeError(RuntimeError):
    """A command failed without confirming that a requested package is absent."""


def run_probe(
    command: Sequence[str],
    *,
    root: Path,
    env: Mapping[str, str],
    allowed: tuple[int, ...] = (0,),
) -> subprocess.CompletedProcess[str]:
    try:
        result = subprocess.run(
            command,
            cwd=root,
            env=dict(env, LC_ALL="C"),
            text=True,
            errors="replace",
            capture_output=True,
            check=False,
        )
    except OSError as error:
        raise ProbeError(f"could not run {shlex.join(command)}: {error}") from error
    if result.returncode not in allowed:
        diagnostics = "\n".join(
            part.rstrip() for part in (result.stdout, result.stderr) if part.strip()
        )
        message = f"{shlex.join(command)} failed with exit status {result.returncode}"
        raise ProbeError(f"{message}\n{diagnostics}" if diagnostics else message)
    return result
