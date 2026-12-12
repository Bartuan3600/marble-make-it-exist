"""Stage the five universal2 PyObjC 13.1 wheels for the bundled CPython 3.12.

These wheels contain only importable modules and dist-info, with no install
scripts or .data relocation. Download at build time only, before code signing.
"""
import hashlib
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

# PyPI release files. Update the version, URLs and checksums together.
WHEELS = {
    "core": (
        "22/52/f8e991a89c6795045a608dcb04486efb1a0bb5b6ac7440b3d6be9414d746",
        "0882594c79adee620a30dcb9ef370dcc2d40c43d5039aa44432b2d36b5af00ff"),
    "framework_cocoa": (
        "4a/87/1d78863d3fbbaba5b3b04dc7316c598c95948eeced8c4acc3bb59e0bd9b0",
        "97c0be3d7142597a7d895fe5e79721e9d2500a472136c017f0cbf27b18d3dda1"),
    "framework_quartz": (
        "a5/14/465bf0460f8f82d36d4dffe0abea6de9f95d0e2088fc6a6cc0345bae2336",
        "c7806ed9f79778b2668c79ce8dc1bc540bfc1de0f77a143eea289dcc078ffb77"),
    "framework_coretext": (
        "71/ef/6eb72fac1827e33878bb3f78780e43f86e83d3326429b0c885e87e6935a0",
        "8f05dc4b00bc325a20dc50f0f446b44c4ac11d84ba1927452e8fc5fd14844587"),
    "framework_applicationservices": (
        "18/6a/f57e974011649cf60cc757a4c2a0e5f2eb986fef13ed5d23d04cb83deb60",
        "c74c5422f8511e8d0bc0d0339874c638ba006916f8741111985fbcc34ea8c1fd"),
}


def stage(cache, destination):
    cache.mkdir(parents=True, exist_ok=True)
    for name, (directory, checksum) in WHEELS.items():
        wheel = cache / f"pyobjc_{name}-13.1-cp312-cp312-macosx_10_13_universal2.whl"
        if not wheel.exists() or hashlib.sha256(wheel.read_bytes()).hexdigest() != checksum:
            with tempfile.TemporaryDirectory(dir=cache) as tmp:
                part = Path(tmp) / wheel.name
                url = f"https://files.pythonhosted.org/packages/{directory}/{wheel.name}"
                subprocess.run(["curl", "-fsSL", "--retry", "2", "--max-time", "60",
                                "-o", str(part), url], check=True)
                if hashlib.sha256(part.read_bytes()).hexdigest() != checksum:
                    raise ValueError(f"Checksum failed for {wheel.name}")
                part.replace(wheel)
        with zipfile.ZipFile(wheel) as archive:
            archive.extractall(destination)


if __name__ == "__main__":
    stage(Path(sys.argv[1]), Path(sys.argv[2]))
