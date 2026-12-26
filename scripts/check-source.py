"""Reject accidental user files in the Git index and verify release ZIP contents."""
import hashlib
import re
import subprocess
import sys
import zipfile
from pathlib import Path

SAFE_PATH = re.compile(
    r"^(?:\.github/workflows/build\.yml|\.gitignore|README\.md|docs/windows\.png|global\.json|Package\.swift|"
    r"(?:Sources|Tests)/[\w/-]+\.swift|scripts/[\w.-]+\.(?:swift|py|sh|ps1)|"
    r"windows/Directory\.Build\.props|windows/Limits\.(?:App|Tests|Core)/"
    r"(?:[\w.-]+\.(?:cs|csproj|js|mjs|xaml)|app\.manifest|Limits\.ico|packages\.lock\.json))$"
)
PRIVATE = [
    rb"(?:/Users/|/home/|(?i:[A-Z]:[\\/]+Users[\\/]+))[\w.-]+[\\/]",
    rb"-----BEGIN (?:[A-Z0-9]+ )?PRIVATE KEY-----",
    rb"\b(?:gh[pousr]_[A-Za-z0-9_]{28,}|github_pat_[A-Za-z0-9_]{24,}|sk-[a-zA-Z0-9_-]{30,}|AKIA[A-Z0-9]{16})\b",
    rb"\beyJ[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}",
    rb"(?i)[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}\b",
    rb"https?://[^/\s:]+:[^/\s@]+@",
]


def require(ok, what):
    if not ok:
        raise SystemExit("Check failed: " + what)


def check_source():
    entries = subprocess.check_output(["git", "ls-files", "--stage", "-z"]).split(b"\0")
    count = 0
    for line in filter(None, entries):
        info, name = line.split(b"\t", 1)
        path = name.decode("utf8")
        mode, oid, stage = info.split()
        require(mode in [b"100644", b"100755"] and stage == b"0" and SAFE_PATH.fullmatch(path), "unexpected path " + path)
        data = subprocess.check_output(["git", "cat-file", "blob", oid.decode()])
        require(len(data) < 500000, "large file " + path)
        if path == "docs/windows.png":
            # Only the reviewed rendering from the offline Windows smoke test may ship.
            require(hashlib.sha256(data).hexdigest() == "6d6ec0e98a539c5a80c135b492d2d0d127cdf713a1afcc653c3bd3c7bba7b8e7",
                    "unreviewed screenshot")
        elif path.endswith(".ico"):
            require(data.startswith(b"\x00\x00\x01\x00"), "invalid icon")
        else:
            data.decode("utf8")
            require(b"\0" not in data, "binary content " + path)
        for i, pattern in enumerate(PRIVATE):
            require(not re.search(pattern, data), f"private-data rule {i + 1} in {path}")
        count += 1
    require(count > 0, "no source files")
    print(f"{count} tracked files passed path and data checks.")


def check_archive(path):
    mac = "macOS" in path.name
    allowed = ["AI-Limits.exe"] if not mac else [
        "Лимиты.app/Contents/" + name for name in [
            "MacOS/Limits", "Info.plist", "_CodeSignature/CodeResources", "Resources/AppIcon.icns"
        ]
    ]
    with zipfile.ZipFile(path) as archive:
        names = []
        for item in archive.infolist():
            name = item.filename
            if mac and not (item.flag_bits & 0x800):
                name = name.encode("cp437").decode("utf8")
            if item.is_dir():
                require(any(file.startswith(name) for file in allowed), "unexpected directory")
                continue
            require(name in allowed and item.file_size < 200_000_000, "unexpected release file")
            names.append(name)
            data = archive.read(item)
            if not mac:
                require(data[:2] == b"MZ", "missing Windows executable")
                offset = int.from_bytes(data[60:64], "little")
                machine = int.from_bytes(data[offset+4:offset+6], "little")
                require(data[offset:offset+4] == b"PE\0\0" and machine == (0xAA64 if "arm64" in path.name else 0x8664), "architecture")
            for pattern in PRIVATE[1:4]:
                require(not re.search(pattern, data), "secret-like value in release file")
        require(sorted(names) == sorted(allowed), "missing or duplicate release files")
    print(hashlib.sha256(path.read_bytes()).hexdigest(), path.name)


if __name__ == "__main__":
    if len(sys.argv) == 1:
        check_source()
    for filename in sys.argv[1:]:
        check_archive(Path(filename))
