# How PyInstaller builds the Mac app. Run build.sh, which prepares what this needs.
import os

from PyInstaller.utils.hooks import collect_data_files, collect_submodules, copy_metadata

VERSION = os.environ["VERSION"]
PARTS = ["cv_scout", "finder", "resume_maker"]

analysis = Analysis(
    ["start.py"],
    datas=[
        ("../website/dist", "web"),
        ("../../../docs/*.md", "docs"),
        ("../../../instructions", "instructions"),
        ("../../../shared/companies.csv", "."),
        *(data for part in PARTS for data in collect_data_files(part)),
        *copy_metadata("mcp"),
    ],
    # The parts are started by name, so PyInstaller can't see that they're needed.
    hiddenimports=[module for part in [*PARTS, "uvicorn"] for module in collect_submodules(part)],
)
program = EXE(PYZ(analysis.pure), analysis.scripts, exclude_binaries=True, name="cv-scout", console=False)
files = COLLECT(program, analysis.binaries, analysis.datas, name="cv-scout")
BUNDLE(
    files,
    name="CV Scout Portable.app",
    icon="../../../shared/icon.png",
    bundle_identifier="com.austinbaccus.cv-scout",
    version=VERSION,
    info_plist={
        "CFBundleVersion": VERSION,
        "LSApplicationCategoryType": "public.app-category.business",
        # What the build server runs. Some libraries are picked for that version.
        "LSMinimumSystemVersion": "15.0",
        "NSHighResolutionCapable": True,
        # The window shows the website over plain http from this same computer.
        "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True, "NSAllowsArbitraryLoads": True},
    },
)
