"""Restore pinned runtime binaries and pure Python packages. No device-side installs."""
import hashlib
import json
import os
import shutil
import subprocess
import tarfile
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CACHE = Path(os.environ.get('WRATH_DEPENDENCY_CACHE', ROOT / '.cache/dependencies'))
PYTHON_URL = 'https://github.com/beeware/Python-Apple-support/releases/download/3.13-b19/Python-3.13-iOS-support.b19.tar.gz'
PYTHON_SHA = 'f1d27dc103e12726381d23e564dca490ebd5ded1ef3d207dce8cdd2deff1dbb7'
FFMPEG_URL = 'https://codeload.github.com/superuser404notfound/FFmpegBuild/tar.gz/refs/tags/4.1.4'
FFMPEG_SHA = 'fb8b5b241568eba9b62199b476860911b2f22e2054d0e18790b9d62c06139871'
# The release curl_cffi's scripts/build.py names.
CURL_URL = ('https://github.com/lexiforest/curl-impersonate/releases/download/v2.4.2/'
            'libcurl-impersonate-v2.4.2.ios-xcframework.tar.gz')
CURL_SHA = '8732e8fdb85e1f048537acfdf51a82aa39b9111897efe6516ca9aeb3aa635656'


def download(url, sha, filename):
    CACHE.mkdir(parents=True, exist_ok=True)
    target = CACHE / filename
    if not target.exists() or hashlib.sha256(target.read_bytes()).hexdigest() != sha:
        temporary = target.with_suffix(target.suffix + '.download')
        try:
            subprocess.run(['curl', '-L', '--fail', '--retry', '2', '--connect-timeout', '20',
                            '--max-time', '300', url, '-o', str(temporary)], check=True)
            if hashlib.sha256(temporary.read_bytes()).hexdigest() != sha:
                raise RuntimeError(f'Checksum mismatch: {filename}')
            temporary.replace(target)
        finally:
            temporary.unlink(missing_ok=True)
    if hashlib.sha256(target.read_bytes()).hexdigest() != sha:
        raise RuntimeError(f'Checksum mismatch: {filename}')
    return target


def is_current(marker, sha):
    """Whether the files next to `marker` came from the archive with this checksum."""
    return marker.is_file() and marker.read_text() == sha


def prepare_python(dependencies):
    python = dependencies / 'Python.xcframework'
    if not is_current(python / '.prepared-sha256', PYTHON_SHA):
        shutil.rmtree(python, ignore_errors=True)
        archive = download(PYTHON_URL, PYTHON_SHA, 'Python.tar.gz')
        with tarfile.open(archive) as source:
            members = (item for item in source if item.name.startswith('Python.xcframework/'))
            source.extractall(dependencies, members=members, filter='data')
        (python / '.prepared-sha256').write_text(PYTHON_SHA)
    return python


def prepare_ffmpeg(dependencies):
    ffmpeg = dependencies / 'FFmpegBuild'
    if is_current(ffmpeg / '.prepared-sha256', FFMPEG_SHA):
        return ffmpeg
    archive = download(FFMPEG_URL, FFMPEG_SHA, 'FFmpeg.tar.gz')
    with tempfile.TemporaryDirectory() as staging, tarfile.open(archive) as source:
        top = source.getmembers()[0].name.split('/')[0] + '/'
        for member in source:
            if not member.name.startswith(top):
                continue
            relative = member.name[len(top):]
            if not relative.startswith(('Sources/', 'LICENSE', 'NOTICE')):
                continue
            # The local manifest links iOS slices only; retain upstream framework metadata.
            if '.dSYM' in relative or '/dSYMs/' in relative:
                continue
            member.name = relative
            source.extract(member, staging, filter='data')
        for entry in Path(staging).iterdir():
            destination = ffmpeg / entry.name
            if destination.exists():
                shutil.rmtree(destination) if destination.is_dir() else destination.unlink()
            shutil.move(entry, destination)
    (ffmpeg / '.prepared-sha256').write_text(FFMPEG_SHA)
    return ffmpeg


def prepare_curl(dependencies):
    curl = dependencies / 'CurlImpersonate'
    if not is_current(curl / '.prepared-sha256', CURL_SHA):
        shutil.rmtree(curl, ignore_errors=True)
        with tarfile.open(download(CURL_URL, CURL_SHA, 'CurlImpersonate.tar.gz')) as source:
            source.extractall(curl, filter='data')
        (curl / '.prepared-sha256').write_text(CURL_SHA)
    return curl


def prepare_packages(dependencies):
    packages = ROOT / 'Wrath/Resources/packages'
    # Start empty, so files from an earlier version of a package never ship.
    shutil.rmtree(packages, ignore_errors=True)
    packages.mkdir(parents=True)
    manifest = json.loads((dependencies / 'python-packages.json').read_text())
    for name, artifact in manifest.items():
        archive = download(artifact['url'], artifact['sha256'], f'{name}-{artifact["version"]}.whl')
        with zipfile.ZipFile(archive) as source:
            source.extractall(packages)
    # Its compiled half is built into the app from Sources/CurlWrapper.
    wrapper = (ROOT / 'Sources/CurlWrapper/wrapper.c').read_text()
    if not wrapper.startswith(f'// curl_cffi {manifest["curl-cffi"]["version"]}:'):
        raise RuntimeError('Run GenerateCurlWrapper.py for this version of curl_cffi.')
    (packages / 'curl_cffi/_wrapper.abi3.so').unlink()
    shutil.rmtree(packages / 'curl_cffi/cli')
    # Only cffi's compiled half runs in the app; PackageIPA.py makes it a framework.
    shutil.rmtree(packages / 'cffi')
    extensions = dependencies / 'PythonExtensions'
    shutil.rmtree(extensions, ignore_errors=True)
    extensions.mkdir()
    for file in packages.glob('*.so'):
        shutil.move(file, extensions / file.name)
    return packages


def copy_licenses(python, ffmpeg, curl, packages):
    licenses = ROOT / 'Wrath/Resources/Licenses'
    licenses.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(ffmpeg / 'LICENSE', licenses / 'FFmpeg.txt')
    for file in (ffmpeg / 'LICENSES').glob('*'):
        if file.is_file():
            name = file.name if file.suffix == '.txt' else file.name + '.txt'
            shutil.copyfile(file, licenses / ('FFmpeg-' + name))
    shutil.copyfile(python / 'lib/python3.13/LICENSE.txt', licenses / 'Python.txt')
    for file in curl.glob('LICENSE*'):
        shutil.copyfile(file, licenses / f'curl-impersonate-{file.name}.txt')
    for folder in packages.glob('*.dist-info'):
        for file in folder.rglob('*'):
            if file.is_file() and file.name.upper().startswith(('LICENSE', 'COPYING')):
                shutil.copyfile(file, licenses / (folder.name.split('-')[0] + '-' + file.name + '.txt'))


def prepare():
    dependencies = ROOT / 'Dependencies'
    python = prepare_python(dependencies)
    ffmpeg = prepare_ffmpeg(dependencies)
    curl = prepare_curl(dependencies)
    packages = prepare_packages(dependencies)
    copy_licenses(python, ffmpeg, curl, packages)
    print('Pinned dependencies prepared.', flush=True)


if __name__ == '__main__':
    prepare()
