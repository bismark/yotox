"""Run with python3 -m unittest discover -s test -p '*_test.py'. No model needed."""
import importlib.util
from pathlib import Path
import unittest
import tempfile
import hashlib
import json
import sys
sys.path.insert(0, str(Path(__file__).parents[1] / "scripts"))

spec = importlib.util.spec_from_file_location('chapterize_confirm', Path(__file__).parents[1] / 'scripts/chapterize_confirm.py')
chapterizer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(chapterizer)


class ChapterizeConfirmTest(unittest.TestCase):
    def result(self, text, start=2.0):
        return dict(text=text, sentences=[dict(tokens=[dict(text=text, start=start)])])

    def test_numeric_word_and_roman_numbers(self):
        for text, expected in [('12', 12), ('eighty', 80), ('thirty-one', 31), ('one hundred and two', 102), ('XIV', 14)]:
            self.assertEqual(chapterizer.chapter_number(text), expected)

    def test_announcement_spans_subword_tokens_and_uses_absolute_time(self):
        result = dict(text='Chapter twenty-one. The Arrival.', sentences=[dict(tokens=[
            dict(text='Chap', start=2.1), dict(text='ter', start=2.2),
            dict(text=' twenty', start=2.5), dict(text='-one.', start=2.8)])])
        found = chapterizer.announcements(result, 100, 102)
        self.assertEqual(found[0]['chapter_number'], 21)
        self.assertAlmostEqual(found[0]['timestamp_seconds'], 102.1)

    def test_rejects_mentions_far_from_boundary_and_unparseable_titles(self):
        self.assertEqual(chapterizer.announcements(self.result('Chapter seven', 10), 100, 102), [])
        self.assertEqual(chapterizer.announcements(self.result('Chapter Sevenfold'), 100, 102), [])
        self.assertEqual(chapterizer.announcements(self.result('An ordinary paragraph'), 100, 102), [])

    def test_opening_probe_can_find_announcement_after_credits(self):
        found = chapterizer.announcements(self.result('Chapter one.', 24), 0, 0, opening=True)
        self.assertEqual(found[0]['timestamp_seconds'], 24)

    def test_consolidation_preserves_numbering_restarts(self):
        detections = [dict(chapter_number=n, timestamp_seconds=t) for n, t in [(1, 10), (1, 10.2), (2, 30), (1, 100)]]
        self.assertEqual([d['timestamp_seconds'] for d in chapterizer.consolidate(detections)], [10, 30, 100])

    def test_retry_is_limited_to_gaps_and_excludes_used_candidates(self):
        pauses = [dict(end_seconds=t, duration_seconds=g) for t, g in [(5, 1), (15, 1), (20, 2), (25, 0.5), (35, 3)]]
        found = [dict(chapter_number=1, timestamp_seconds=10), dict(chapter_number=3, timestamp_seconds=30)]
        retries = chapterizer.retry_candidates(pauses, found, 3, {20}, 1)
        self.assertEqual([p['end_seconds'] for p in retries], [15])

    def test_expected_count_catches_missing_last_chapter(self):
        found = [dict(chapter_number=1, timestamp_seconds=10)]
        self.assertEqual(chapterizer.missing_numbers(found, 3), [2, 3])

    def test_cached_probe_runs_without_loading_model_or_decoding_audio(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            audio = root / 'source.m4b'
            audio.write_bytes(b'fake source; cache test must never decode it')
            runner = chapterizer.Transcriber(audio, root, 'test-model', root)
            start, duration = 8.0, 12.0
            key = hashlib.sha256(f'{runner.source_key}:{start}:{duration}'.encode()).hexdigest()[:20]
            (root / f'{key}.wav').write_bytes(b'cached clip')
            (root / f'{key}.json').write_text(json.dumps(self.result('Chapter three.')))
            result = runner.probe(10.0)
            self.assertEqual(result['detections'][0]['chapter_number'], 3)
            self.assertEqual(result['detections'][0]['timestamp_seconds'], 10.0)
            self.assertIsNone(runner.model)
            self.assertEqual(runner.cached_clips, 1)
            self.assertEqual(runner.new_clips, 0)

    def test_cache_identity_uses_content_not_path_size_or_mtime(self):
        import os
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            first, moved = root / 'first.m4b', root / 'moved.m4b'
            first.write_bytes(b'aaaa')
            moved.write_bytes(b'aaaa')
            one = chapterizer.Transcriber(first, root, 'test-model', root).source_key
            two = chapterizer.Transcriber(moved, root, 'test-model', root).source_key
            self.assertEqual(one, two)
            stat = first.stat()
            first.write_bytes(b'bbbb')
            os.utime(first, ns=(stat.st_atime_ns, stat.st_mtime_ns))
            changed = chapterizer.Transcriber(first, root, 'test-model', root).source_key
            self.assertNotEqual(one, changed)

    def test_reference_evaluation_requires_identity_and_one_to_one_match(self):
        found = [dict(chapter_number=1, timestamp_seconds=10), dict(chapter_number=2, timestamp_seconds=30)]
        report = chapterizer.compare(found, [(1, 10), (1, 11), (3, 30)])
        self.assertEqual(report['matched'], 1)
        self.assertEqual(report['missed_chapters'], [1, 3])
        self.assertEqual(report['extra_detections'], 1)


if __name__ == '__main__':
    unittest.main()
