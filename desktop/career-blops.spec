# How PyInstaller builds the Mac app. Run build.sh, which prepares what this needs.
import os

from PyInstaller.utils.hooks import collect_data_files, collect_submodules, copy_metadata

VERSION = os.environ["VERSION"]
PARTS = ["career_blops", "finder", "resume_maker"]

analysis = Analysis(
    ["start.py"],
    datas=[
        ("../web/dist", "web"),
        ("../docs/*.md", "docs"),
        ("../instructions", "instructions"),
        *(data for part in PARTS for data in collect_data_files(part)),
        *copy_metadata("mcp"),
    ],
    # The parts are started by name, so PyInstaller can't see that they're needed.
    hiddenimports=[module for part in [*PARTS, "uvicorn"] for module in collect_submodules(part)],
)
program = EXE(PYZ(analysis.pure), analysis.scripts, exclude_binaries=True, name="career-blops", console=False)
files = COLLECT(program, analysis.binaries, analysis.datas, name="career-blops")
BUNDLE(
    files,
    name="Career Blops.app",
    icon="icon.png",
    bundle_identifier="com.austinbaccus.career-blops",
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
