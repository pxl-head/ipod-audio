"""Build and test a Windows/Linux desktop archive on its native host."""
import importlib.metadata
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / 'build' / 'portable'
DIST = ROOT / 'dist'
NAME = 'iPod Audio'


def build():
    os.chdir(ROOT)
    manifest = {'Windows': ('windows', 'x64', 'zip', 'AMD64'),
                'Linux': ('linux', 'x64', 'gztar', 'x86_64')}
    if platform.system() not in manifest:
        raise SystemExit('Run this packager on Windows or Linux.')
    system, arch, kind, machine = manifest[platform.system()]
    if platform.machine().lower() != machine.lower():
        raise SystemExit(f'This build expects {machine}, got {platform.machine()}.')
    WORK.mkdir(parents=True, exist_ok=True)
    DIST.mkdir(exist_ok=True)
    resource = ROOT / 'Resources'
    icon = ['--icon', str(resource / 'PortableIcon.ico')] if system == 'windows' else []
    subprocess.run([sys.executable, '-m', 'PyInstaller', '--clean', '--noconfirm', '--onedir', '--windowed',
                    '--paths', str(ROOT), '--name', NAME, '--distpath', str(WORK / 'dist'), '--workpath', str(WORK / 'work'),
                    '--specpath', str(WORK), '--add-data', f'{resource / "PortableIcon.png"}:Resources', *icon,
                    str(ROOT / 'portable' / 'app.py')], check=True)
    product = WORK / 'dist' / NAME
    shutil.copy2(ROOT / 'README.md', product / 'README.md')
    licenses = product / 'Third-party notices'
    licenses.mkdir(exist_ok=True)
    meta = importlib.metadata.distribution('pyinstaller')
    for entry in meta.files or ():
        if entry.name == 'COPYING.txt':
            shutil.copy2(meta.locate_file(entry), licenses / 'PyInstaller.txt')
            break
    else:
        raise RuntimeError('PyInstaller license not found in the installed distribution.')
    notice = ('CPython: https://docs.python.org/3/license.html\n'
              'Tcl and Tk: https://www.tcl-lang.org/software/tcltk/license.html\n'
              'PyInstaller bootloader: see PyInstaller.txt and its special exception.\n'
              'FFmpeg is not included. Install it separately.\n')
    (licenses / 'Components.txt').write_text(notice, encoding='utf-8')
    prefix = Path(sys.base_prefix)
    docs = Path('/usr/share/doc')
    version = f'{sys.version_info.major}.{sys.version_info.minor}'
    for path in [prefix / 'LICENSE.txt', prefix / 'LICENSE', docs / f'libpython{version}' / 'copyright']:
        if path.is_file():
            shutil.copy2(path, licenses / 'Python.txt')
            break
    for label, doc_pattern in [('Tcl', 'libtcl*/copyright'), ('Tk', 'libtk*/copyright')]:
        candidates = list(docs.glob(doc_pattern)) if system == 'linux' else []
        candidates += list((product / '_internal').glob(f'_{label.lower()}_data/license*'))
        candidates += list(prefix.glob(f'tcl/{label.lower()}*/license*'))
        for candidate in candidates[:1]:
            shutil.copy2(candidate, licenses / (label + '.txt'))
    runner = ['xvfb-run', '-a'] if system == 'linux' else []
    with tempfile.TemporaryDirectory(prefix='archive-test-', dir=WORK) as tmp:
        staging = Path(tmp)
        archive = shutil.make_archive(str(staging / f'iPod-Audio-{system}-{arch}'), kind, product.parent, product.name)
        extracted = staging / 'extracted'
        shutil.unpack_archive(archive, extracted)
        binary = extracted / NAME / (NAME + '.exe' if system == 'windows' else NAME)
        subprocess.run([*runner, sys.executable, '-m', 'Tests.gui_portable', str(binary)], check=True, timeout=110)
        target = DIST / Path(archive).name
        Path(archive).replace(target)
    print(f'Built and smoke-tested: {target}')


if __name__ == '__main__':
    build()
