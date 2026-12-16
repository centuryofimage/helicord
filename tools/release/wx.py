# /// script
# requires-python = ">=3.11"
# ///
"""Fetch and build wxWidgets for the installer window (install/gui).

    uv run tools/release/wx.py [--force]

Downloads the pinned source release from GitHub, checks its sha256, and builds
one static library (static CRT, small size, only the parts we use) into
local/deps/wxwidgets/{include,lib}. Nothing is installed system-wide.

Windows: needs Visual Studio 2022 with the C++ workload; its bundled CMake and Ninja
are used. Linux: needs cmake, ninja and GTK 3's headers (Ubuntu: cmake ninja-build
libgtk-3-dev), and compiles with Zig, for the same old glibc as the core (build.zig).

wxWidgets only publishes DLL builds, so the static library is built here.
"""

import argparse
import hashlib
import json
import os
import shlex
import shutil
import subprocess
import sys
import urllib.request
import zipfile
from pathlib import Path

VERSION = "3.4.0"
URL = f"https://github.com/wxWidgets/wxWidgets/releases/download/v{VERSION}/wxWidgets-{VERSION}.zip"
SHA256 = "3a2eaecd33dc7df15f7538998a63e9b628fe92f4d9c0f2314c29ea77cde9393f"

ROOT = Path(__file__).resolve().parents[2]
DEST = ROOT / "local/deps/wxwidgets"
WINDOWS = sys.platform == "win32"

# Everything bundled with wxWidgets is off: the window needs no image formats,
# and each library left in would need its own notice in licenses/.
OPTIONS = {
    "CMAKE_BUILD_TYPE": "MinSizeRel",
    "wxBUILD_SHARED": "OFF",
    # No asserts in what we ship.
    "wxBUILD_DEBUG_LEVEL": "0",
    "wxBUILD_MONOLITHIC": "ON",
    "wxBUILD_USE_STATIC_RUNTIME": "ON",
    "wxBUILD_PRECOMP": "OFF",
    "wxBUILD_SAMPLES": "OFF",
    "wxBUILD_TESTS": "OFF",
    "wxBUILD_DEMOS": "OFF",
    "wxBUILD_LOCALES": "OFF",
    "wxUSE_REGEX": "OFF",
    "wxUSE_ZLIB": "OFF",
    "wxUSE_EXPAT": "OFF",
    "wxUSE_LIBJPEG": "OFF",
    "wxUSE_LIBPNG": "OFF",
    "wxUSE_LIBTIFF": "OFF",
    "wxUSE_LIBWEBP": "OFF",
    "wxUSE_NANOSVG": "OFF",
    "wxUSE_LIBLZMA": "OFF",
    "wxUSE_OPENGL": "OFF",
    "wxUSE_MEDIACTRL": "OFF",
    "wxUSE_WEBVIEW": "OFF",
    "wxUSE_STC": "OFF",
    "wxUSE_RIBBON": "OFF",
    "wxUSE_RICHTEXT": "OFF",
    "wxUSE_AUI": "OFF",
    "wxUSE_PROPGRID": "OFF",
    "wxUSE_HTML": "OFF",
    "wxUSE_XRC": "OFF",
    "wxUSE_ARTPROVIDER_TANGO": "OFF", # needs PNG
    "wxUSE_WXHTML_HELP": "OFF", # needs HTML
    "wxUSE_SVG": "OFF", # needs PNG
}
if not WINDOWS:
    # Each of these would be one more library the user has to have.
    OPTIONS |= {name: "OFF" for name in (
        "wxUSE_GTKPRINT", "wxUSE_LIBGNOMEVFS", "wxUSE_LIBMSPACK", "wxUSE_LIBNOTIFY", "wxUSE_LIBSDL",
        "wxUSE_DETECT_SM", "wxUSE_SECRETSTORE", "wxUSE_SOUND", "wxUSE_SPELLCHECK", "wxUSE_XTEST", "wxUSE_GLCANVAS_EGL",
        "wxUSE_WEBREQUEST", "wxUSE_FSWATCHER", "wxUSE_PRINTING_ARCHITECTURE",
    )}

TRIM = "/d1trimfile:" if WINDOWS else "-ffile-prefix-map="
PREFIX = "C:/wxwidgets" if WINDOWS else "/wxwidgets"
LINUX_TARGET = "x86_64-linux-gnu.2.31"
# Debian's libc headers are in the second folder, and libtiff's .pc file on Debian 12 asks for it by
# name. It would come before Zig's libc; pkg-config leaves out what it's told is a system folder.
PKG_CONFIG = {"PKG_CONFIG_SYSTEM_INCLUDE_PATH": "/usr/include:/usr/include/x86_64-linux-gnu"}


def stamp() -> str:
    """What the library in deps/ was built from; a change means a rebuild."""
    return json.dumps({"version": VERSION, "sha256": SHA256, "options": OPTIONS, "flags": [TRIM, PREFIX]}, indent=1)


def ready() -> bool:
    f = DEST / "stamp.json"
    return f.exists() and f.read_text(encoding="utf-8") == stamp()


def download() -> Path:
    path = DEST / f"wxWidgets-{VERSION}.zip"
    if not path.exists():
        print(f"downloading {URL}")
        part = path.with_suffix(".part")
        with urllib.request.urlopen(URL) as r, open(part, "wb") as f:
            shutil.copyfileobj(r, f)
        part.replace(path)
    with open(path, "rb") as f:
        got = hashlib.file_digest(f, "sha256").hexdigest()
    if got != SHA256:
        path.unlink()
        sys.exit(f"{path.name}: sha256 is {got}, expected {SHA256}")
    return path


def visual_studio() -> Path:
    vswhere = Path(os.environ["ProgramFiles(x86)"]) / "Microsoft Visual Studio/Installer/vswhere.exe"
    out = subprocess.run(
        [vswhere, "-latest", "-products", "*", "-property", "installationPath",
         "-requires", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64"],
        capture_output=True, text=True, check=True,
    ).stdout.strip()
    if not out:
        sys.exit("no Visual Studio with the C++ tools found")
    return Path(out)


def vs_env(vs: Path) -> dict[str, str]:
    """The environment vcvars64.bat sets up."""
    cmd = f'"{vs / "VC/Auxiliary/Build/vcvars64.bat"}" >nul && set'
    out = subprocess.run(f'cmd /d /s /c "{cmd}"', capture_output=True, text=True, check=True).stdout
    return dict(line.split("=", 1) for line in out.splitlines() if "=" in line[1:])


def windows_tools(src: Path) -> tuple[Path, dict[str, str], list[str]]:
    """cmake, the environment to run it in, and its options for the compiler."""
    vs = visual_studio()
    env = vs_env(vs)
    # Log calls embed __FILE__, and with it the user name in this folder's
    # path. cl.exe reads extra flags from CL; this one cuts the prefix off.
    env["CL"] = f'{TRIM}"{src}"'
    tools = vs / "Common7/IDE/CommonExtensions/Microsoft/CMake"
    # cl.exe by name: MSYS2's gcc is often first on PATH.
    return tools / "CMake/bin/cmake.exe", env, [
        f"-DCMAKE_MAKE_PROGRAM={tools / 'Ninja/ninja.exe'}", "-DCMAKE_C_COMPILER=cl", "-DCMAKE_CXX_COMPILER=cl",
    ]


def linux_tools(src: Path) -> tuple[Path, dict[str, str], list[str]]:
    zig = shutil.which("zig") or sys.exit("zig isn't on the PATH")
    cmake = shutil.which("cmake") or sys.exit("cmake isn't on the PATH")
    # CMake wants a compiler that is one file. GTK's headers include X11's,
    # which are in /usr/include, after Zig's own libc.
    # wxWidgets names the time it was built, which would make every build differ.
    args = f"-target {LINUX_TARGET} -idirafter /usr/include -Wno-builtin-macro-redefined '-D__DATE__=\"\"' '-D__TIME__=\"\"'"
    options = []
    for name, args in {"cc": f"cc {args}", "c++": f"c++ {args}", "ar": "ar", "ranlib": "ranlib"}.items():
        script = DEST / f"zig-{name}"
        script.write_text(f'#!/bin/sh\nexec {shlex.quote(zig)} {args} "$@"\n')
        script.chmod(0o755)
        variable = {"cc": "C_COMPILER", "c++": "CXX_COMPILER"}.get(name, name.upper())
        options.append(f"-DCMAKE_{variable}={script}")
    # Where Debian and Ubuntu keep libraries; Zig, unlike their gcc, doesn't say.
    options.append("-DCMAKE_LIBRARY_ARCHITECTURE=x86_64-linux-gnu")
    flags = f"{TRIM}{src}={PREFIX}"
    return Path(cmake), dict(os.environ) | PKG_CONFIG, [*options, f"-DCMAKE_C_FLAGS={flags}", f"-DCMAKE_CXX_FLAGS={flags}"]


def main() -> None:
    ap = argparse.ArgumentParser(description="fetch and build wxWidgets into local/deps/wxwidgets")
    ap.add_argument("--force", action="store_true", help="rebuild even if it is up to date")
    args = ap.parse_args()
    if ready() and not args.force:
        print(f"wxWidgets {VERSION} is ready in {DEST}")
        return

    DEST.mkdir(parents=True, exist_ok=True)
    archive = download()
    (DEST / "stamp.json").unlink(missing_ok=True)
    src, build = DEST / "src", DEST / "build"
    for d in (src, build, DEST / "include", DEST / "lib"):
        shutil.rmtree(d, ignore_errors=True)
    with zipfile.ZipFile(archive) as z:
        z.extractall(src)

    cmake, env, compiler = (windows_tools if WINDOWS else linux_tools)(src)
    subprocess.run(
        [cmake, "-S", src, "-B", build, "-G", "Ninja", *compiler,
         # Baked into the library, so not a path from this machine. The real
         # one is given to --install below.
         f"-DCMAKE_INSTALL_PREFIX={PREFIX}",
         *(f"-D{k}={v}" for k, v in OPTIONS.items())],
        env=env, check=True,
    )
    subprocess.run([cmake, "--build", build], env=env, check=True)
    subprocess.run([cmake, "--install", build, "--prefix", DEST], env=env, check=True)
    shutil.copy(src / "docs" / "licence.txt", DEST / "licence.txt")

    # The source and objects take over 500 MB; the archive is enough to redo it.
    shutil.rmtree(build, ignore_errors=True)
    shutil.rmtree(src, ignore_errors=True)
    (DEST / "stamp.json").write_text(stamp(), encoding="utf-8")
    print(f"wxWidgets {VERSION} is ready in {DEST}")


if __name__ == "__main__":
    main()
