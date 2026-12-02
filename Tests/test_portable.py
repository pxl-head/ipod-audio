import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from portable.core import Batch, Cancelled, Options, collect, find_tools


class ConversionTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='ipod-audio-')
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.album = self.root / 'Альбом' / 'CD 1'
        self.album.mkdir(parents=True)
        self.source = self.album / '01 — Трек.flac'
        self.tools = find_tools()
        self.ffmpeg('-f', 'lavfi', '-i', 'sine=d=0.4', '-ac', '2', '-c:a', 'flac',
                    '-metadata', 'title=Тест', '-metadata', 'artist=Музыкант', self.source)

    def ffmpeg(self, *args):
        return subprocess.check_output([self.tools[0], '-v', 'error', *map(str, args)])

    def probe(self, out):
        return json.loads(subprocess.check_output([self.tools[1], '-v', 'error', '-of', 'json',
                                                   '-show_streams', '-show_format', str(out)]))

    def test_alac_pcm_tags_folders_and_no_overwrite(self):
        before = self.source.read_bytes()
        tracks = collect([self.album.parent, self.source])
        self.assertEqual(len(tracks), 1)
        dest = self.root / 'out'
        job = Batch(self.tools)
        out = job.convert(tracks[0], dest, Options())
        self.assertEqual(out.relative_to(dest), Path('Альбом/CD 1/01 — Трек.m4a'))
        report = self.probe(out)
        audio = report['streams'][0]
        self.assertEqual((audio['codec_name'], audio['sample_rate'], audio['channels'], audio['bits_per_raw_sample']),
                         ('alac', '44100', 2, '16'))
        self.assertEqual(report['format']['tags']['title'], 'Тест')
        self.assertEqual(report['format']['tags']['artist'], 'Музыкант')
        self.assertEqual(self.ffmpeg('-i', self.source, '-f', 's16le', '-'),
                         self.ffmpeg('-i', out, '-f', 's16le', '-'))
        self.assertEqual(self.source.read_bytes(), before)
        first = out.read_bytes()
        self.assertEqual(job.convert(tracks[0], dest, Options()).name, '01 — Трек (2).m4a')
        self.assertIsNone(job.convert(tracks[0], dest, Options(skip=True)))
        self.assertEqual(out.read_bytes(), first)

    def test_lossy_profiles_and_high_resolution(self):
        hi = self.album / 'hi.wav'
        self.ffmpeg('-f', 'lavfi', '-i', 'sine=r=96000:d=0.4', '-c:a', 'pcm_s24le', hi)
        track = collect([hi])[0]
        for codec in ['aac', 'mp3', 'alac']:
            with self.subTest(codec=codec):
                out = Batch(self.tools).convert(track, None, Options(codec, 160))
                self.assertEqual(out.parent, self.album / 'iPod Audio')
                stream = self.probe(out)['streams'][0]
                self.assertEqual((stream['codec_name'], stream['sample_rate'], stream['channels']), (codec, '44100', 2))
                if codec == 'aac':
                    self.assertEqual(stream['profile'], 'LC')
                if codec == 'alac':
                    self.assertEqual(stream['bits_per_raw_sample'], '16')
        self.assertEqual(len(collect([self.album])), 2)

    def test_cover_and_stream_metadata(self):
        cover = self.root / 'cover.png'
        self.ffmpeg('-f', 'lavfi', '-i', 'color=red:s=64x64', '-frames:v', '1', '-threads:v', '1', '-update', '1', cover)
        covered = self.album / 'cover.flac'
        self.ffmpeg('-i', self.source, '-i', cover, '-map', '0:a', '-map', '1:v', '-c', 'copy',
                    '-disposition:v', 'attached_pic', covered)
        track = collect([covered])[0]
        out = Batch(self.tools).convert(track, None, Options())
        self.assertEqual(self.probe(out)['streams'][1]['disposition']['attached_pic'], 1)
        out = Batch(self.tools).convert(track, None, Options(cover=False))
        self.assertEqual(len(self.probe(out)['streams']), 1)
        opus = self.album / 'title.opus'
        self.ffmpeg('-i', self.source, '-c:a', 'libopus', opus)
        out = Batch(self.tools).convert(collect([opus])[0], None, Options())
        self.assertEqual(self.probe(out)['format']['tags']['title'], 'Тест')

    def test_error_and_cancellation_leave_no_outputs(self):
        broken = self.album / 'broken.flac'
        broken.write_bytes(b'not audio')
        dest = self.root / 'out'
        with self.assertRaises(ValueError):
            Batch(self.tools).convert(collect([broken])[0], dest, Options())
        job = Batch(self.tools)
        job.cancel()
        with self.assertRaises(Cancelled):
            job.convert(collect([self.source])[0], dest, Options())
        self.assertFalse(list(dest.rglob('*')))

    @unittest.skipIf(os.name == 'nt', 'Windows symlink creation requires additional privileges')
    def test_queue_skips_symbolic_links(self):
        linked = self.album / 'link.flac'
        linked.symlink_to(self.source)
        self.assertEqual(len(collect([self.album])), 1)


if __name__ == '__main__':
    unittest.main()
