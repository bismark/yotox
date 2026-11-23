"""Small real-audio tests for the resumable splitter; no speech model required."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
sys.path.insert(0, str(Path(__file__).parents[1] / 'scripts'))
import chapterize_artifacts as artifacts


@unittest.skipUnless(shutil.which('ffmpeg') and shutil.which('ffprobe'), 'FFmpeg required')
class ChapterizeArtifactsTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.audio = self.root / 'source.m4b'
        subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i',
                        'sine=frequency=440:duration=2', '-c:a', 'aac', str(self.audio)], check=True)
        self.report = self.root / 'report.json'
        self.data = dict(audio=str(self.audio), chapters=[dict(chapter_number=1, timestamp_seconds=0.0),
                         dict(chapter_number=2, timestamp_seconds=1.0)], missing_numbers=[], sequence_warnings=[],
                         provenance=dict(source_sha256=artifacts.sha256(self.audio)))
        self.report.write_text(json.dumps(self.data))
        self.args = argparse.Namespace(report=self.report, output=self.root / 'splits')

    def test_split_checks_outputs_and_rerun_does_not_rewrite(self):
        artifacts.split_report(self.args)
        outputs = sorted(self.args.output.glob('chapter_*.m4b'))
        self.assertEqual(len(outputs), 2)
        old = [(p.stat().st_mtime_ns, artifacts.sha256(p)) for p in outputs]
        artifacts.split_report(self.args)
        self.assertEqual(old, [(p.stat().st_mtime_ns, artifacts.sha256(p)) for p in outputs])
        outputs[0].write_bytes(b'changed')
        with self.assertRaisesRegex(ValueError, 'Existing output changed'):
            artifacts.split_report(self.args)

    def test_missing_chapters_fail_before_writing_audio(self):
        self.data['missing_numbers'] = [2]
        self.report.write_text(json.dumps(self.data))
        with self.assertRaisesRegex(ValueError, 'Unresolved chapters'):
            artifacts.split_report(self.args)
        self.assertFalse(self.args.output.exists())

    def test_wrong_source_rejected(self):
        self.data['provenance']['source_sha256'] = 'incorrect'
        self.report.write_text(json.dumps(self.data))
        with self.assertRaisesRegex(ValueError, 'Source changed'):
            artifacts.split_report(self.args)
        self.assertFalse(self.args.output.exists())


if __name__ == '__main__':
    unittest.main()
