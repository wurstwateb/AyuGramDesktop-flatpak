#!/usr/bin/env bash
set -euo pipefail

python_bin=/usr/bin/python3.11
xml_check='import pyexpat, xml.etree.ElementTree as ET; assert ET.fromstring("<releases/>").tag == "releases"; print(pyexpat.EXPAT_VERSION)'
if ! "$python_bin" -c "$xml_check"; then
	"$python_bin" -m pip install --disable-pip-version-check uv==0.8.22
	uv python install 3.11
	python_bin="$(uv python find --managed-python 3.11)"
	"$python_bin" -c "$xml_check"
fi
command -v ccache

export PATH="/usr/lib64/ccache:$PATH"
export CCACHE_DIR=/ccache
export CCACHE_BASEDIR=/usr/src/tdesktop
export CCACHE_COMPRESS=1
export CC='ccache gcc'
export CXX='ccache g++'

/usr/src/tdesktop/Telegram/build/docker/centos_env/build.sh \
	-D TDESKTOP_API_ID="${TDESKTOP_API_ID:?}" \
	-D TDESKTOP_API_HASH="${TDESKTOP_API_HASH:?}" \
	-DPython3_EXECUTABLE="$python_bin" -D USE_CCACHE=ON

ccache -s
