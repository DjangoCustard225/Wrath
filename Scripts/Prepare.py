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
PYTHON_URL = 'https://github.com/beeware/Python-Apple-support/releases/download/3.13-b20/Python-3.13-iOS-support.b20.tar.gz'
PYTHON_SHA = '817b564fc4cc89be39ae1b165c8e1840efcbbfa3dfdd4e66dc2937319ce229a5'
FFMPEG_URL = 'https://codeload.github.com/superuser404notfound/FFmpegBuild/tar.gz/refs/tags/4.4.0'
FFMPEG_SHA = 'd3be77423948ceb178a11129701718c1727810aa31b04ce224b576f5c3cbfd9f'
# The release curl_cffi's scripts/build.py names.
CURL_URL = ('https://github.com/lexiforest/curl-impersonate/releases/download/v2.4.2/'
            'libcurl-impersonate-v2.4.2.ios-xcframework.tar.gz')
CURL_SHA = '8732e8fdb85e1f048537acfdf51a82aa39b9111897efe6516ca9aeb3aa635656'
# FFmpeg can't write MP3 without it.
LAME_URL = 'https://downloads.sourceforge.net/project/lame/lame/4.1/lame-4.1.tar.gz'
LAME_SHA = '9e429838b6f7d222c1c8b13aba22adf51a3dbb5e85ef835a1a9dc3d17967bb11'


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


def prepare_lame(dependencies):
    """The encoder's sources, built with the app. Dependencies/Lame/config.h stands in for its configure script."""
    lame = dependencies / 'Lame'
    if is_current(lame / '.prepared-sha256', LAME_SHA):
        return lame
    with tempfile.TemporaryDirectory() as staging, tarfile.open(download(LAME_URL, LAME_SHA, 'Lame.tar.gz')) as source:
        source.extractall(staging, filter='data')
        root = next(Path(staging).iterdir())
        for name in ('libmp3lame', 'include'):
            shutil.rmtree(lame / name, ignore_errors=True)
            # Reading MP3s, which FFmpeg does, needs more than these.
            shutil.copytree(root / name, lame / name, ignore=lambda folder, names: [
                name for name in names
                if name == 'mpglib_interface.c' or not (name.endswith(('.c', '.h')) or (Path(folder) / name).is_dir())])
        shutil.copyfile(root / 'COPYING', lame / 'COPYING')
    (lame / '.prepared-sha256').write_text(LAME_SHA)
    return lame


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
    # Manuals and completions for a command line.
    for folder in packages.glob('*.data'):
        shutil.rmtree(folder)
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


def copy_licenses(python, ffmpeg, curl, lame, packages):
    licenses = ROOT / 'Wrath/Resources/Licenses'
    licenses.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(ffmpeg / 'LICENSE', licenses / 'FFmpeg.txt')
    for file in (ffmpeg / 'LICENSES').glob('*'):
        if file.is_file():
            name = file.name if file.suffix == '.txt' else file.name + '.txt'
            shutil.copyfile(file, licenses / ('FFmpeg-' + name))
    shutil.copyfile(python / 'lib/python3.13/LICENSE.txt', licenses / 'Python.txt')
    shutil.copyfile(lame / 'COPYING', licenses / 'LAME.txt')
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
    lame = prepare_lame(dependencies)
    packages = prepare_packages(dependencies)
    copy_licenses(python, ffmpeg, curl, lame, packages)
    print('Pinned dependencies prepared.', flush=True)


if __name__ == '__main__':
    prepare()
