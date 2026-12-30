#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Use a separate cache to avoid writing to ~/Library during the build.
export PYINSTALLER_CONFIG_DIR="$PWD/build/pyinstaller-cache"
"${POD_PYTHON:-python3}" -m PyInstaller --noconfirm --clean --onedir \
    --name HomePodReader --distpath build/helpers --workpath build/pyi \
    --specpath build --collect-submodules pyatv --collect-submodules zeroconf \
    --copy-metadata pyatv homepod/reader.py
