"""Read the native WiX Burn manifest and verify the installer product identities."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
from xml.etree import ElementTree as ET


def verify_registration(version, sdk):
    numeric = [int(n) for n in version.split(".")]
    major, minor, patch = (int(n) for n in sdk.split("-")[0].split("."))
    # Arcade's FileVersion combines the upstream SDK minor and feature band.
    if len(numeric) != 4 or numeric[:2] != [major, minor * 100 + patch // 100] or numeric[2] // 100 != patch % 100:
        raise ValueError(f"Unexpected WiX Burn registration version {numeric} for {sdk}")
    if sdk.rsplit('.', 1)[-1].endswith('0') and numeric[3] % 100 != 1:
        raise ValueError(f"Initial train revision requires Arcade build-of-day 1: {version}")


def verify(exe, sdk, runtime):
    with exe.open("rb") as binary:
        binary.seek(0x3c)
        pe = int.from_bytes(binary.read(4), "little")
        binary.seek(pe)
        header = binary.read(24)
        if header[:4] != b"PE\0\0":
            raise ValueError("Invalid installer PE header")
        sections = struct.unpack_from("<H", header, 6)[0]
        binary.seek(struct.unpack_from("<H", header, 20)[0], 1)
        burn = next(s for s in (binary.read(40) for _ in range(sections)) if s[:8] == b".wixburn")
        binary.seek(struct.unpack_from("<I", burn, 20)[0])
        info = binary.read(52)
        magic, version = struct.unpack_from("<II", info)
        offset = struct.unpack_from("<I", info, 24)[0]
        mode, count, size = struct.unpack_from("<III", info, 40)
        if (magic, version, mode) != (0x00F14300, 2, 1) or count < 1 or not 0 < size <= 16 * 1024 * 1024:
            raise ValueError("Unsupported WiX Burn manifest cabinet")
        binary.seek(offset)
        cabinet = binary.read(size)
        if len(cabinet) != size or not cabinet.startswith(b"MSCF"):
            raise ValueError("Incomplete WiX Burn manifest cabinet")
    with tempfile.TemporaryDirectory() as temp:
        path = Path(temp, "ux.cab")
        path.write_bytes(cabinet)
        manifest = ET.fromstring(subprocess.check_output(["7z", "x", "-so", "-tcab", str(path), "0"]))
    variables = {v.get("Id"): v.get("Value") for v in manifest.findall("{*}Variable")}
    for name, value in (("DOTNETSDKVERSION", sdk), ("DOTNETRUNTIMEVERSION", runtime), ("ASPNETCOREVERSION", runtime)):
        if variables.get(name) != value:
            raise ValueError(f"{name} was {variables.get(name)!r}, expected {value!r}")
    registration = manifest.find("{*}Registration")
    if registration is None:
        raise ValueError("Missing WiX Burn registration")
    verify_registration(registration.attrib["Version"], sdk)
    return registration.attrib["Id"], registration.attrib["Version"]


if __name__ == "__main__":
    registration_id, registration_version = verify(Path(sys.argv[1]), sys.argv[2], sys.argv[3])
    if sys.argv[4:] == ["--registration-id"]:
        print(registration_id)
    else:
        print("Validated SDK, runtime and ASP.NET Core versions and native registration", registration_version)
