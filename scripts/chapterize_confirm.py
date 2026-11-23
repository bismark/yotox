#!/usr/bin/env python3
"""Confirm silence candidates with one locally loaded Parakeet model.

Run with the Python environment containing parakeet_mlx. --help needs only stdlib.
Audio stays local; the model is downloaded from Hugging Face on first use.
"""
import argparse
from dataclasses import asdict
import hashlib
import json
from pathlib import Path
import re
import subprocess
import time

from chapterize_artifacts import sha256, versions, ffmpeg_version

DEFAULT_MODEL = "mlx-community/parakeet-tdt-0.6b-v3"
DEFAULT_REVISION = "ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15"

WORDS = dict(zip(
    'zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen'.split(),
    range(20)))
WORDS.update(dict(zip('twenty thirty forty fifty sixty seventy eighty ninety'.split(), range(20, 100, 10))))
NUMBER = r'(?:\d+|[ivxlcdm]+\b|' + '|'.join(sorted(WORDS, key=len, reverse=True)) + r')(?:[ -]+(?:hundred|and|' + '|'.join(sorted(WORDS, key=len, reverse=True)) + r'))*'
ANNOUNCEMENT = re.compile(r'\bchapter\s+(' + NUMBER + r')\b', re.I)


def chapter_number(text):
    text = text.lower().strip()
    if text.isdigit():
        return int(text)
    if re.fullmatch('[ivxlcdm]+', text):
        values = dict(i=1, v=5, x=10, l=50, c=100, d=500, m=1000)
        return sum(-values[c] if i + 1 < len(text) and values[c] < values[text[i + 1]] else values[c]
                   for i, c in enumerate(text))
    total = 0
    for word in re.split('[ -]+', text):
        if word == 'hundred':
            total *= 100
        else:
            total += WORDS.get(word, 0)
    return total


def announcements(result, clip_start, anchor, opening=False):
    # Tokens may be subwords, so concatenate exactly as returned by Parakeet.
    tokens = [t for s in result.get('sentences', []) for t in s.get('tokens', [])]
    text = ''.join(t['text'] for t in tokens)
    offsets, position = [], 0
    for token in tokens:
        offsets.append((position, position + len(token['text']), token))
        position += len(token['text'])
    found = []
    for match in ANNOUNCEMENT.finditer(text):
        token = next((t for start, end, t in offsets if start <= match.start() < end), None)
        if token is None:
            continue
        timestamp = clip_start + token['start']
        if not opening and abs(timestamp - anchor) > 4:
            continue
        number = chapter_number(match.group(1))
        if 0 < number <= 9999:
            found.append(dict(chapter_number=number, timestamp_seconds=timestamp,
                              announcement=match.group(0), transcript=result.get('text', text)))
    return found


def consolidate(detections):
    """Merge overlapping probes of the same announcement, retain later number restarts."""
    ordered = []
    for detection in sorted(detections, key=lambda d: d['timestamp_seconds']):
        if any(d['chapter_number'] == detection['chapter_number'] and
               abs(d['timestamp_seconds'] - detection['timestamp_seconds']) < 5 for d in ordered):
            continue
        ordered.append(detection)
    return ordered


def missing_numbers(detections, expected):
    # Expected count is explicitly a single numbering sequence, not a multipart TOC.
    highest = expected or max((d['chapter_number'] for d in detections), default=0)
    present = {d['chapter_number'] for d in detections}
    return [n for n in range(1, highest + 1) if n not in present]


def retry_candidates(pauses, detections, expected, used, limit):
    selected = {}
    for number in missing_numbers(detections, expected):
        before = [d for d in detections if d['chapter_number'] < number]
        after = [d for d in detections if d['chapter_number'] > number]
        start = max(before, key=lambda d: d['chapter_number'])['timestamp_seconds'] if before else 0
        end = min(after, key=lambda d: d['chapter_number'])['timestamp_seconds'] if after else float('inf')
        for pause in pauses:
            anchor = pause['end_seconds']
            if start < anchor < end and anchor not in used:
                selected[anchor] = pause
    return sorted(selected.values(), key=lambda p: (-p['duration_seconds'], p['end_seconds']))[:limit]


def compare(detections, references, tolerance=2):
    # Match by chapter identity as well as time; labels never influence detection.
    matches, missed, used = [], [], set()
    for number, timestamp in references:
        eligible = [(i, d) for i, d in enumerate(detections) if i not in used and
                    d['chapter_number'] == number and abs(d['timestamp_seconds'] - timestamp) <= tolerance]
        if eligible:
            i, detection = min(eligible, key=lambda pair: abs(pair[1]['timestamp_seconds'] - timestamp))
            used.add(i)
            matches.append(dict(chapter_number=number, offset_seconds=detection['timestamp_seconds'] - timestamp))
        else:
            missed.append(number)
    return dict(matched=len(matches), reference_count=len(references), missed_chapters=missed,
                extra_detections=len(detections) - len(used), matches=matches)


class Transcriber:
    def __init__(self, audio, work_dir, model_name, cache_dir, revision=DEFAULT_REVISION):
        self.audio, self.work_dir, self.model_name = audio, work_dir, model_name
        self.cache_dir, self.model = cache_dir, None
        self.new_clips, self.cached_clips, self.input_seconds = 0, 0, 0
        self.revision = revision
        self.provenance = dict(source_sha256=sha256(audio), model=model_name, revision=revision,
                               runner_sha256=sha256(__file__), environment=versions(),
                               ffmpeg_version=ffmpeg_version(), seed=0, dtype='bfloat16', decoding='greedy',
                               probe_recipe='16k-mono-pcm-opening45-before2-duration12-v1')
        self.source_key = hashlib.sha256(json.dumps(self.provenance, sort_keys=True).encode()).hexdigest()

    def probe(self, anchor, opening=False):
        start, duration = (0.0, 45.0) if opening else (max(0.0, anchor - 2), 12.0)
        key = hashlib.sha256(f'{self.source_key}:{start}:{duration}'.encode()).hexdigest()[:20]
        clip = self.work_dir / f'{key}.wav'
        transcript = self.work_dir / f'{key}.json'
        if transcript.exists() and clip.exists():
            result = json.loads(transcript.read_text())
            self.cached_clips += 1
        else:
            subprocess.run(['ffmpeg', '-v', 'error', '-nostdin', '-y', '-ss', str(start),
                            '-i', str(self.audio), '-t', str(duration), '-vn', '-ac', '1', '-ar', '16000',
                            str(clip)], check=True)
            if self.model is None:
                from huggingface_hub import snapshot_download
                from parakeet_mlx import from_pretrained
                print(f'Loading {self.model_name}@{self.revision} once...', flush=True)
                snapshot = snapshot_download(self.model_name, revision=self.revision,
                                             allow_patterns=['config.json', 'model.safetensors'],
                                             cache_dir=self.cache_dir)
                self.model = from_pretrained(snapshot)
            import mlx.core as mx
            from parakeet_mlx import DecodingConfig, Greedy
            # Reset per clip: processing order and retries cannot change the random stream.
            mx.random.seed(0)
            result = asdict(self.model.transcribe(str(clip), dtype=mx.bfloat16,
                                                 decoding_config=DecodingConfig(decoding=Greedy())))
            temporary = transcript.with_suffix('.json.tmp')
            temporary.write_text(json.dumps(result, indent=2))
            temporary.replace(transcript)
            self.new_clips += 1
            self.input_seconds += duration
        found = announcements(result, start, anchor, opening)
        for detection in found:
            detection.update(clip_path=str(clip), clip_start_seconds=start,
                             candidate_seconds=anchor, transcript_path=str(transcript))
        return dict(candidate_seconds=anchor, clip_path=str(clip), clip_start_seconds=start,
                    transcript=result.get('text', ''), transcript_path=str(transcript), detections=found)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('report', type=Path, help='JSON produced by mix yotox.chapterize')
    parser.add_argument('--output', type=Path, default=Path('/tmp/yotox-confirmed.json'))
    parser.add_argument('--work-dir', type=Path, default=Path('/tmp/yotox-chapter-probes'))
    parser.add_argument('--model', default=DEFAULT_MODEL)
    parser.add_argument('--model-revision', help='Exact Hugging Face commit; required for custom models')
    parser.add_argument('--model-cache', type=Path, default=Path('/tmp/yotox-parakeet-models'))
    parser.add_argument('--min-gap', type=float, default=1.5)
    parser.add_argument('--expected-chapters', type=int, help='Single sequence 1..N; omit for multipart numbering')
    parser.add_argument('--retry-limit', type=int, default=200, help='Maximum extra clips in missing-number regions')
    parser.add_argument('--limit', type=int, help='Smoke test: probe only first N silence candidates, disable retries')
    parser.add_argument('--reference', type=Path, help='Chapter N label file, evaluation only')
    args = parser.parse_args()
    if args.min_gap <= 0 or args.retry_limit < 0 or (args.limit is not None and args.limit <= 0) or (args.expected_chapters is not None and args.expected_chapters <= 0):
        parser.error('Require min-gap > 0, retry-limit >= 0, limit > 0, expected-chapters > 0')
    if args.model_revision is None:
        if args.model != DEFAULT_MODEL:
            parser.error('Custom models require --model-revision with an exact commit hash')
        args.model_revision = DEFAULT_REVISION
    if not re.fullmatch(r'[0-9a-f]{40}', args.model_revision):
        parser.error('--model-revision must be an exact 40-character commit hash')
    data = json.loads(args.report.read_text())
    audio = Path(data['audio'])
    if not audio.is_file():
        parser.error(f'Audio not found: {audio}')
    protected = {audio.resolve(), args.report.resolve()}
    if args.reference:
        protected.add(args.reference.resolve())
    if args.output.resolve() in protected or Path(str(args.output) + '.labels.txt').resolve() in protected:
        parser.error('Output must not overwrite audio or inputs')
    args.work_dir.mkdir(parents=True, exist_ok=True)
    args.model_cache.mkdir(parents=True, exist_ok=True)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    pauses = data['pauses']
    candidates = [p for p in pauses if p['duration_seconds'] >= args.min_gap]
    if args.limit:
        candidates = candidates[:args.limit]
    runner = Transcriber(audio, args.work_dir, args.model, args.model_cache, args.model_revision)
    started = time.monotonic()
    probes, detections, used = [], [], set()

    def probe(anchor, phase, opening=False):
        result = runner.probe(anchor, opening)
        result['phase'] = phase
        for detection in result['detections']:
            detection['phase'] = phase
        probes.append(result)
        detections.extend(result['detections'])
        used.add(anchor)
        print(f'[{len(probes)}] {phase} {anchor:.2f}s: {result["transcript"][:110]}', flush=True)

    probe(0.0, 'opening', opening=True)
    for candidate in candidates:
        probe(candidate['end_seconds'], 'initial')
    found = consolidate(detections)
    restarts = any(b['chapter_number'] <= a['chapter_number'] for a, b in zip(found, found[1:]))
    retries = []
    if not args.limit and not restarts:
        while len(retries) < args.retry_limit:
            remaining = retry_candidates(pauses, consolidate(detections), args.expected_chapters, used, 1)
            if not remaining:
                break
            candidate = remaining[0]
            retries.append(candidate)
            probe(candidate['end_seconds'], 'retry')
            ordered = consolidate(detections)
            if any(b['chapter_number'] <= a['chapter_number'] for a, b in zip(ordered, ordered[1:])):
                break
    found = consolidate(detections)
    sequence_warnings = [dict(previous=a['chapter_number'], current=b['chapter_number'],
                              timestamp_seconds=b['timestamp_seconds'])
                         for a, b in zip(found, found[1:]) if b['chapter_number'] <= a['chapter_number']]
    report = dict(audio=str(audio), model=args.model, experimental=True, chapters=found,
                  provenance=dict(**runner.provenance, silence_report_sha256=sha256(args.report)),
                  missing_numbers=missing_numbers(found, args.expected_chapters),
                  sequence_warnings=sequence_warnings,
                  note='Detections require review. Missing-number checks assume a single sequence; restarts are retained and flagged.',
                  probes=probes, rejected_candidates=[p for p in probes if not p['detections']],
                  stats=dict(elapsed_seconds=time.monotonic() - started, new_clips=runner.new_clips,
                             cached_clips=runner.cached_clips, recognition_input_seconds=runner.input_seconds,
                             total_probe_seconds=45 + (len(probes) - 1) * 12,
                             initial_candidates=len(candidates), retry_candidates=len(retries)),
                  settings=vars(args).copy())
    if args.reference:
        references = []
        for line in args.reference.read_text().splitlines():
            match = re.match(r'^([\d.]+)\s+[\d.]+\s+Chapter\s+(\d+)', line)
            if match:
                references.append((int(match[2]), float(match[1])))
        if not references:
            parser.error('Reference contains no Chapter N labels')
        report['evaluation'] = compare(found, references)
    args.output.write_text(json.dumps(report, indent=2, default=str))
    labels = '\n'.join(f'{d["timestamp_seconds"]:.6f}\t{d["timestamp_seconds"]:.6f}\tChapter {d["chapter_number"]}' for d in found)
    Path(str(args.output) + '.labels.txt').write_text(labels + '\n')
    print(f'Found {len(found)} announcements; missing numbers: {report["missing_numbers"]}', flush=True)
    print(f'Report: {args.output}', flush=True)
    if 'evaluation' in report:
        print(f'Reference matches within 2 seconds: {report["evaluation"]["matched"]}/{report["evaluation"]["reference_count"]}', flush=True)


if __name__ == '__main__':
    main()
