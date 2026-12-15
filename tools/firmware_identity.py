"""Match an explicitly recorded firmware/ELF pair, including host-build variants."""
from pathlib import Path


def matches_firmware(firmware, binary_sha256, elf_sha256):
    for candidate in [firmware, *firmware.get("host_builds", [])]:
        suffix = Path(candidate.get("path", firmware["path"])).suffix
        digest = {".bin": binary_sha256, ".elf": elf_sha256}.get(suffix)
        if (digest is not None and candidate["sha256"] == digest
                and candidate.get("elf_sha256", elf_sha256) == elf_sha256):
            return True
    return False
