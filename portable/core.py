"""Local FFmpeg conversion for the Windows and Linux editions."""
import json
import os
from dataclasses import dataclass
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import threading

FORMATS = ('alac', 'aac', 'mp3')
BITRATES = (128, 160, 192, 224, 256, 320)
OUTPUT_DIR = 'iPod Audio'
DEMUXERS = 'flac,wav,aiff,mov,mp4,m4a,3gp,3g2,mj2,aac,mp3,ogg,asf,ape,wv,caf,matroska,webm'
EXTENSIONS = set('flac wav wave aiff aif aifc alac m4a mp4 aac mp3 ogg oga opus wma ape wv caf mka webm'.split())
INPUT_OPTIONS = ('-protocol_whitelist', 'file', '-format_whitelist', DEMUXERS)


@dataclass(frozen=True)
class Options:
    format: str = 'alac'
    bitrate: int = 192
    cover: bool = True
    skip: bool = False

    def __post_init__(self):
        if self.format not in FORMATS or self.bitrate not in BITRATES:
            raise ValueError('Неизвестный профиль или битрейт.')


@dataclass(frozen=True)
class Track:
    path: Path
    folders: tuple = ()


def is_link(path):
    info = path.lstat()
    return stat.S_ISLNK(info.st_mode) or bool(getattr(info, 'st_file_attributes', 0) & 0x400)


def collect(inputs):
    tracks = {}

    def add(path, folders=()):
        try:
            if path.suffix.lower()[1:] in EXTENSIONS and not is_link(path) and path.is_file():
                tracks.setdefault(os.path.normcase(str(path)), Track(path, folders))
        except OSError:
            pass

    for item in inputs:
        path = Path(os.path.abspath(item))
        try:
            if is_link(path):
                continue
        except OSError:
            continue
        if not path.is_dir():
            add(path)
            continue
        for parent, dirs, files in os.walk(path):
            base = Path(parent)
            kept = []
            for name in dirs:
                try:
                    if name.casefold() != OUTPUT_DIR.casefold() and not name.startswith('.') and not is_link(base / name):
                        kept.append(name)
                except OSError:
                    pass
            dirs[:] = sorted(kept, key=str.casefold)
            for name in sorted(files, key=str.casefold):
                if not name.startswith('.'):
                    relative = (path.name,) if path.name else ()
                    add(base / name, relative + base.relative_to(path).parts)
    return list(tracks.values())


def find_tools():
    env_path = os.environ.get('PATH', os.defpath)
    if os.name == 'nt':
        # Search only explicitly configured absolute directories for native .exe files.
        # Avoid Windows command shims and implicit current-directory lookup.
        for folder in env_path.split(os.pathsep):
            base = Path(os.path.expandvars(folder.strip('"')))
            if base.is_absolute():
                tools = tuple(base / (name + '.exe') for name in ('ffmpeg', 'ffprobe'))
                if all(tool.is_file() for tool in tools):
                    return tuple(map(str, tools))
    else:
        safe_path = os.pathsep.join(v for v in env_path.split(os.pathsep) if os.path.isabs(v))
        tools = tuple(shutil.which(name, path=safe_path) for name in ('ffmpeg', 'ffprobe'))
        if all(tools):
            return tools
    raise ValueError('FFmpeg и ffprobe не найдены. Установи FFmpeg, добавь его в PATH и перезапусти приложение.')


def subprocess_env():
    env = dict(os.environ)
    env.pop('FFREPORT', None)
    if getattr(sys, 'frozen', False) and sys.platform.startswith('linux'):
        original = env.pop('LD_LIBRARY_PATH_ORIG', None)
        if original is None:
            env.pop('LD_LIBRARY_PATH', None)
        else:
            env['LD_LIBRARY_PATH'] = original
    return env


class Cancelled(Exception):
    pass


class Batch:
    def __init__(self, tools):
        self.tools = tools
        self._lock = threading.Lock()
        self._cancelled = False
        self._active = None

    def cancel(self):
        with self._lock:
            self._cancelled = True
            if self._active is not None:
                try:
                    self._active.kill()
                except ProcessLookupError:
                    pass

    def _check(self):
        if self._cancelled:
            raise Cancelled()

    def _run(self, tool, args, probe=False):
        # Avoid inherited console windows in the Windows desktop app.
        flags = getattr(subprocess, 'CREATE_NO_WINDOW', 0)
        with tempfile.TemporaryFile() as output:
            with self._lock:
                self._check()
                proc = subprocess.Popen([tool, *map(str, args)], stdin=subprocess.DEVNULL,
                                        stdout=output if probe else subprocess.DEVNULL,
                                        stderr=subprocess.DEVNULL if probe else output,
                                        env=subprocess_env(), creationflags=flags)
                self._active = proc
            try:
                code = proc.wait()
            finally:
                with self._lock:
                    self._active = None
                    self._check()
            output.seek(0)
            if code:
                details = output.read(16000).decode('utf-8', 'replace').strip() if not probe else ''
                raise ValueError(details or f'{Path(tool).name}: не удалось обработать аудио (код {code}).')
            return output.read(1048577)

    def convert(self, track, output, options):
        with self._lock:
            self._check()
        ffmpeg, ffprobe = self.tools
        source = track.path
        folder = Path(output).joinpath(*track.folders) if output is not None else source.parent / OUTPUT_DIR
        ext = '.mp3' if options.format == 'mp3' else '.m4a'

        def destination(i):
            suffix = f' ({i})' if i != 1 else ''
            limit = 245 - len(suffix)
            stem = source.stem.encode('utf-8')[:limit].decode('utf-8', 'ignore')
            return folder / (stem + suffix + ext)

        if options.skip and os.path.lexists(destination(1)):
            return None
        probe = self._run(ffprobe, ['-v', 'error', *INPUT_OPTIONS, '-show_entries',
                                    'stream=index,codec_name,codec_type:stream_disposition=attached_pic,default',
                                    '-of', 'json', source], probe=True)
        streams = json.loads(probe).get('streams', [])
        audio = [s for s in streams if s.get('codec_type') == 'audio']
        if not audio:
            raise ValueError('В файле нет звуковой дорожки.')
        stream = next((s for s in audio if s.get('disposition', {}).get('default')), audio[0])
        index = stream['index']
        args = ['-hide_banner', '-nostdin', '-v', 'error', '-xerror', *INPUT_OPTIONS, '-i', source,
                '-map', f'0:{index}', '-map_metadata', '0', '-map_metadata', f'0:s:{index}',
                '-map_chapters', '-1', '-ar', '44100', '-ac', '2']
        if options.format == 'alac':
            args += ['-af', 'aresample=osr=44100:osf=s16p:dither_method=triangular', '-sample_fmt', 's16p', '-c:a', 'alac']
        elif options.format == 'aac':
            args += ['-c:a', 'aac', '-profile:a', 'aac_low', '-b:a', f'{options.bitrate}k']
        else:
            args += ['-c:a', 'libmp3lame', '-b:a', f'{options.bitrate}k', '-id3v2_version', '3']
        if options.cover:
            art = next((s for s in streams if s.get('codec_type') == 'video'
                        and s.get('codec_name') in ('mjpeg', 'png')
                        and s.get('disposition', {}).get('attached_pic')), None)
            if art is not None:
                args += ['-map', f"0:{art['index']}", '-c:v', 'copy', '-disposition:v', 'attached_pic',
                         '-metadata:s:v', 'comment=Cover (front)']
        if options.format != 'mp3':
            args += ['-movflags', '+faststart', '-f', 'ipod']
        folder.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix='.ipod-audio-', dir=folder) as temp:
            partial = Path(temp) / ('audio' + ext)
            self._run(ffmpeg, [*args, partial])
            if not partial.stat().st_size:
                raise ValueError('Кодировщик вернул пустой файл.')
            with self._lock:
                self._check()
                for number in range(1, 10001):
                    target = destination(number)
                    try:
                        # On Windows rename refuses replacement; on Unix a hard link creates exclusively.
                        (os.rename if os.name == 'nt' else os.link)(partial, target)
                    except FileExistsError:
                        if options.skip:
                            return None
                    else:
                        return target
        raise ValueError('Не удалось подобрать свободное имя файла.')
