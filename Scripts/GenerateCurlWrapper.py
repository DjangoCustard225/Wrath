"""Rewrite Sources/CurlWrapper for a new curl_cffi release, from its source archive on PyPI.

    uv run --no-project --with cffi==2.1.1 --with setuptools Scripts/GenerateCurlWrapper.py curl_cffi-0.17.1.tar.gz

Then pin the same version in Dependencies/python-packages.json, and the libcurl-impersonate release named in its
scripts/build.py in Prepare.py.
"""
import sys
import tarfile
import tempfile
from importlib.metadata import version
from pathlib import Path

from cffi import FFI

TARGET = Path(__file__).resolve().parent.parent / 'Sources/CurlWrapper'


def main(archive):
    with tempfile.TemporaryDirectory() as folder:
        with tarfile.open(archive) as source:
            source.extractall(folder, filter='data')
        root = next(Path(folder).iterdir())
        for name in ('shim.c', 'shim.h'):
            (TARGET / name).write_bytes((root / 'ffi' / name).read_bytes())
        builder = FFI()
        builder.set_source('curl_cffi._wrapper', '#include "shim.h"')
        builder.cdef((root / 'ffi/cdef.c').read_text())
        generated = Path(folder) / 'wrapper.c'
        builder.emit_c_code(str(generated))
        release = root.name.removeprefix('curl_cffi-')
        note = (f'// curl_cffi {release}: ffi/cdef.c compiled by cffi {version("cffi")}. '
                'Do not edit; Scripts/GenerateCurlWrapper.py writes this.\n')
        (TARGET / 'wrapper.c').write_text(note + generated.read_text())


if __name__ == '__main__':
    main(sys.argv[1])
