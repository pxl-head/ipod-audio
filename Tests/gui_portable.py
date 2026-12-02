"""Exercise the real GUI controls and inspect the produced audio independently."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from portable.core import find_tools


def run(command):
    ffmpeg, ffprobe = find_tools()
    with tempfile.TemporaryDirectory(prefix='ipod-audio-gui-') as tmp:
        root = Path(tmp)
        source = root / 'Альбом'
        source.mkdir()
        dest = root / 'Выход'
        for name in ('Один', 'Два'):
            subprocess.run([ffmpeg, '-v', 'error', '-f', 'lavfi', '-i', 'sine=d=0.4', '-c:a', 'flac',
                            str(source / (name + '.flac'))], check=True, timeout=30)
        receipt = root / 'receipt.json'
        subprocess.run([*command, '--smoke', str(source), str(dest), str(receipt)], check=True, timeout=50)
        assert json.loads(receipt.read_text(encoding='utf-8')) == ['Готово', 'Готово']
        for name in ('Один', 'Два'):
            path = dest / source.name / (name + '.m4a')
            data = subprocess.check_output([ffprobe, '-v', 'error', '-of', 'json', '-show_streams', str(path)], timeout=20)
            audio = json.loads(data)['streams'][0]
            assert (audio['codec_name'], audio['sample_rate'], audio['channels'], audio['bits_per_raw_sample']) == ('alac', '44100', 2, '16')
        print('PASS GUI: queue -> Convert button -> two valid ALAC outputs')


if __name__ == '__main__':
    run(sys.argv[1:])
