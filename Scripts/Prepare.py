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
CACHE = Path(os.environ.get('WRATH_DEPENDENCY_CACHE', '/tmp/wrath-dependencies'))
PYTHON_URL = 'https://github.com/beeware/Python-Apple-support/releases/download/3.13-b19/Python-3.13-iOS-support.b19.tar.gz'
PYTHON_SHA = 'f1d27dc103e12726381d23e564dca490ebd5ded1ef3d207dce8cdd2deff1dbb7'
FFMPEG_URL = 'https://codeload.github.com/superuser404notfound/FFmpegBuild/tar.gz/refs/tags/4.1.4'
FFMPEG_SHA = 'fb8b5b241568eba9b62199b476860911b2f22e2054d0e18790b9d62c06139871'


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
    return packages


def copy_licenses(python, ffmpeg, packages):
    licenses = ROOT / 'Wrath/Resources/Licenses'
    licenses.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(ffmpeg / 'LICENSE', licenses / 'FFmpeg.txt')
    for file in (ffmpeg / 'LICENSES').glob('*'):
        if file.is_file():
            name = file.name if file.suffix == '.txt' else file.name + '.txt'
            shutil.copyfile(file, licenses / ('FFmpeg-' + name))
    shutil.copyfile(python / 'lib/python3.13/LICENSE.txt', licenses / 'Python.txt')
    for folder in packages.glob('*.dist-info'):
        for file in folder.rglob('*'):
            if file.is_file() and file.name.upper().startswith(('LICENSE', 'COPYING')):
                shutil.copyfile(file, licenses / (folder.name.split('-')[0] + '-' + file.name + '.txt'))


def prepare():
    dependencies = ROOT / 'Dependencies'
    python = prepare_python(dependencies)
    ffmpeg = prepare_ffmpeg(dependencies)
    packages = prepare_packages(dependencies)
    copy_licenses(python, ffmpeg, packages)
    print('Pinned dependencies prepared.', flush=True)


if __name__ == '__main__':
    prepare()
