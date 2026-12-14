"""A resolved distribution candidate and its immutable wheel identity."""

import re
import urllib.parse
from dataclasses import dataclass, field

from packaging.utils import parse_wheel_filename
from packaging.version import Version

from .configuration import TAG_RANK


@dataclass(frozen=True)
class Distribution:
    name: str
    version: Version


@dataclass(frozen=True)
class Wheel(Distribution):
    filename: str
    url: str
    digest: str

    # Preference depends on the interpreter and is excluded from the saved wheel identity.
    tag_rank: int = field(compare=False, repr=False)

    def __post_init__(self) -> None:
        if not isinstance(self.digest, str) or not re.fullmatch(r"[0-9a-f]{64}", self.digest):
            raise ValueError(f"Expected a SHA-256 hash for {self.filename}")

        if not isinstance(self.url, str) or "\0" in self.url:
            raise ValueError(f"Invalid wheel URL: {self.filename}")

        url = urllib.parse.urlsplit(self.url)
        if not (
            (url.scheme == "https" and url.hostname)
            or (url.scheme == "file" and url.path.startswith("/"))
        ):
            raise ValueError(f"Wheel URL must use HTTPS or a local file: {self.filename}")

    @staticmethod
    def parse_filename(name: str, filename: str, *, portable: bool = False) -> tuple[Version, int]:
        if not isinstance(filename, str) or any(char in filename for char in ("/", "\\", "\0")):
            raise ValueError(f"Invalid wheel filename: {filename!r}")

        distribution, version, _, tags = parse_wheel_filename(filename)
        rank = _best_tag_rank(tags, portable)
        if distribution != name or rank is None:
            raise ValueError(f"Incompatible wheel: {filename}")
        return version, rank

    @classmethod
    def from_record(cls, name: str, record: dict) -> "Wheel":
        try:
            version = Version(record["version"])
            filename = record["filename"]
            expected, rank = cls.parse_filename(name, filename)
            if version != expected:
                raise ValueError(f"Wheel version does not match its filename: {filename}")
            return cls(name, version, filename, record["url"], record["digest"], rank)
        except (KeyError, TypeError) as error:
            raise ValueError(f"Invalid saved wheel record for {name!r}") from error

    def record(self) -> dict:
        return {
            "version": str(self.version),
            "url": self.url,
            "digest": self.digest,
            "filename": self.filename,
        }


def _best_tag_rank(tags, portable: bool) -> int | None:
    # Destination markers describe dependencies but cannot establish a target ABI.
    if portable:
        tags = (tag for tag in tags if tag.abi == "none" and tag.platform == "any")
    return min((TAG_RANK[tag] for tag in tags if tag in TAG_RANK), default=None)


@dataclass(frozen=True)
class Candidate:
    distribution: Distribution
    extras: frozenset[str]

    @property
    def name(self) -> str:
        return self.distribution.name

    @property
    def version(self) -> Version:
        return self.distribution.version
