"""Downloads PostgreSQL for this computer into build/postgres.

The builds are Zonky's, which run from any folder: https://github.com/zonkyio/embedded-postgres-binaries
"""

import hashlib
import io
import platform
import shutil
import tarfile
import urllib.request
import zipfile
from pathlib import Path

VERSION = "17.12.0"
BUILDS = {
    ("Darwin", "arm64"): ("darwin-arm64v8", "31fcf0b329fa909e050c1bc615bdb0fd6180add1043c2612f5acd5a086449c0b"),
    ("Linux", "x86_64"): ("linux-amd64", "7a8951dc117490f2d4161600836c8b1055306aff86e0a472aad55457651e5cbd"),
}
TARGET = Path(__file__).resolve().parent / "build" / "postgres"


def main() -> None:
    build, checksum = BUILDS[platform.system(), platform.machine()]
    name = f"embedded-postgres-binaries-{build}"
    address = f"https://repo1.maven.org/maven2/io/zonky/test/postgres/{name}/{VERSION}/{name}-{VERSION}.jar"
    with urllib.request.urlopen(address, timeout=120) as answer:
        data = answer.read()
    if hashlib.sha256(data).hexdigest() != checksum:
        raise SystemExit(f"{address} isn't the file it was before")

    shutil.rmtree(TARGET, ignore_errors=True)
    TARGET.mkdir(parents=True)
    with zipfile.ZipFile(io.BytesIO(data)) as jar:
        archive = next(n for n in jar.namelist() if n.endswith(".txz"))
        with tarfile.open(fileobj=io.BytesIO(jar.read(archive))) as files:
            files.extractall(TARGET, filter="data")
    link_copies(TARGET / "lib")


def link_copies(folder: Path) -> None:
    """The Mac build has each library three times, under different names. Links save about 150 MB."""
    seen: dict[str, Path] = {}
    # The longest name has the full version, so that is the one to keep.
    for file in sorted((f for f in folder.iterdir() if f.is_file() and not f.is_symlink()), key=lambda f: -len(f.name)):
        same = seen.setdefault(hashlib.sha256(file.read_bytes()).hexdigest(), file)
        if same is not file:
            file.unlink()
            file.symlink_to(same.name)


if __name__ == "__main__":
    main()
