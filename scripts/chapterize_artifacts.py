#!/usr/bin/env python3
"""Archive an approved chapterization or replay its exact lossless split recipe.

Uses Python's standard library and FFmpeg only. No recognition or model download.
"""
import argparse
import hashlib
import importlib.metadata
import json
import math
from pathlib import Path
import platform
import shutil
import subprocess

SCHEMA = 1
SPLIT_RECIPE = 'aac-stream-copy-v1'


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def versions():
    return dict(python=platform.python_version(), platform=platform.platform(),
                packages=dict(sorted((d.metadata['Name'], d.version) for d in importlib.metadata.distributions())))


def ffmpeg_version():
    return subprocess.check_output(['ffmpeg', '-version'], text=True)


def split_args(audio, output, number, start, duration, count, title=None, track=None):
    return ['ffmpeg', '-v', 'error', '-nostdin', '-n', '-ss', f'{start:.6f}',
            '-i', str(audio), '-t', f'{duration:.6f}', '-map', '0:a:0',
            '-c:a', 'copy', '-map_chapters', '-1', '-metadata', f'title={title or f"Chapter {number}"}',
            '-metadata', f'track={track if track is not None else number}/{count}', str(output)]


def audio_duration(audio):
    return float(subprocess.check_output(['ffprobe', '-v', 'error', '-show_entries', 'format=duration',
                                         '-of', 'default=noprint_wrappers=1:nokey=1', str(audio)], text=True))


def validate_chapters(chapters, duration):
    if not chapters:
        raise ValueError('No chapters')
    numbers = [c['chapter_number'] for c in chapters]
    if len(set(numbers)) != len(numbers):
        raise ValueError('This split recipe requires unique chapter numbers; multipart naming is not implemented')
    starts = [c['timestamp_seconds'] for c in chapters]
    if not all(0 <= start < duration for start in starts) or not all(a < b for a, b in zip(starts, starts[1:])):
        raise ValueError('Chapter timestamps must be ordered and within the source duration')


def checked_member(root, name):
    path = (root / name).resolve()
    if not path.is_relative_to(root.resolve()):
        raise ValueError(f'Artifact path escapes bundle: {name}')
    return path


def verify_bundle(root, audio):
    manifest = json.loads((root / 'manifest.json').read_text())
    if manifest['schema'] != SCHEMA or manifest['split_recipe'] != SPLIT_RECIPE:
        raise ValueError('Unsupported manifest or split recipe')
    if sha256(audio) != manifest['source']['sha256']:
        raise ValueError('Source audio SHA-256 does not match; refusing to use these boundaries')
    for name, expected in manifest['files'].items():
        if sha256(checked_member(root, name)) != expected:
            raise ValueError(f'Artifact checksum mismatch: {name}')
    chapters = json.loads((root / 'chapters.json').read_text())
    validate_chapters(chapters, manifest['source']['duration_seconds'])
    return manifest, chapters


def archive(args):
    report = json.loads(args.report.read_text())
    audio = Path(report['audio'])
    duration = audio_duration(audio)
    chapters = [dict(chapter_number=c['chapter_number'], timestamp_seconds=c['timestamp_seconds'])
                for c in report['chapters']]
    validate_chapters(chapters, duration)
    if report.get('missing_numbers') or report.get('sequence_warnings'):
        raise ValueError('Resolve missing chapters and sequence warnings before archiving')
    # Do not merge into or overwrite an existing approved bundle.
    root = args.bundle
    root.mkdir(parents=True, exist_ok=False)
    (root / 'probes').mkdir()
    (root / 'code').mkdir()
    copied = {}

    def copy(source, name):
        destination = root / name
        shutil.copyfile(source, destination)
        copied[name] = sha256(destination)
        return name

    probes = []
    for index, probe in enumerate(report['probes']):
        entry = dict(candidate_seconds=probe['candidate_seconds'], clip_start_seconds=probe['clip_start_seconds'],
                     phase=probe['phase'])
        for key, extension in [('clip_path', 'wav'), ('transcript_path', 'json')]:
            entry[key] = copy(Path(probe[key]), f'probes/{index:04d}.{extension}')
        probes.append(entry)
    (root / 'chapters.json').write_text(json.dumps(chapters, indent=2) + '\n')
    copied['chapters.json'] = sha256(root / 'chapters.json')
    (root / 'probes.json').write_text(json.dumps(probes, indent=2) + '\n')
    copied['probes.json'] = sha256(root / 'probes.json')
    copy(args.report, 'recognition-report.json')
    if args.scan_report:
        copy(args.scan_report, 'silence-report.json')
    for script in ['chapterize_confirm.py', 'chapterize_artifacts.py']:
        copy(Path(__file__).parent / script, f'code/{script}')
    model = dict(name=report['model'], revision=args.model_snapshot.name, files={})
    for name in ['config.json', 'model.safetensors']:
        model['files'][name] = sha256(args.model_snapshot / name)
    expected = {}
    for chapter in chapters:
        name = f'chapter_{chapter["chapter_number"]}.m4b'
        expected[name] = sha256(args.splits / name)
    environment = versions()
    (root / 'requirements.lock.txt').write_text(''.join(f'{name}=={version}\n' for name, version in environment['packages'].items()))
    copied['requirements.lock.txt'] = sha256(root / 'requirements.lock.txt')
    manifest = dict(schema=SCHEMA, split_recipe=SPLIT_RECIPE, source=dict(path=str(audio),
                    sha256=sha256(audio), duration_seconds=duration), model=model,
                    environment=environment, ffmpeg_version=ffmpeg_version(), files=copied,
                    expected_splits=expected,
                    provenance_note='Archived after listening approval. Package versions describe the archive environment; use the preserved transcripts for exact detection replay.')
    (root / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print(f'Archived {len(chapters)} approved boundaries and {len(probes)} probes: {root}')


def replay(args):
    manifest, chapters = verify_bundle(args.bundle, args.audio)
    if ffmpeg_version() != manifest['ffmpeg_version']:
        raise ValueError('FFmpeg build differs from the archived build; exact byte replay requires the same build')
    args.output.mkdir(parents=True, exist_ok=False)
    duration = manifest['source']['duration_seconds']
    for index, chapter in enumerate(chapters):
        start = chapter['timestamp_seconds']
        end = chapters[index + 1]['timestamp_seconds'] if index + 1 < len(chapters) else duration
        name = f'chapter_{chapter["chapter_number"]}.m4b'
        output = args.output / name
        subprocess.run(split_args(args.audio, output, chapter['chapter_number'], start, end - start, len(chapters)), check=True)
        if sha256(output) != manifest['expected_splits'][name]:
            raise ValueError(f'Replay differs from approved output: {name}')
    print(f'All {len(chapters)} splits reproduced byte for byte: {args.output}')


def parse_timestamp(text):
    """Accept absolute book time as seconds, MM:SS or HH:MM:SS, with fractions."""
    parts = str(text).split(':')
    try:
        if len(parts) == 1:
            seconds = float(parts[0])
        elif len(parts) in (2, 3):
            leading = [int(part) for part in parts[:-1]]
            tail = float(parts[-1])
            if any(part < 0 for part in leading) or not 0 <= tail < 60:
                raise ValueError()
            if len(parts) == 3 and leading[1] >= 60:
                raise ValueError()
            seconds = tail + leading[-1] * 60 + (leading[0] * 3600 if len(parts) == 3 else 0)
        else:
            raise ValueError()
        if not math.isfinite(seconds) or seconds < 0:
            raise ValueError()
        return seconds
    except ValueError:
        raise argparse.ArgumentTypeError('Use seconds, MM:SS or HH:MM:SS.mmm for --outro-start')


def split_report(args):
    report = json.loads(args.report.read_text())
    if report.get('missing_numbers') or report.get('sequence_warnings'):
        raise ValueError('Unresolved chapters: inspect the recognition report before splitting')
    audio = Path(report['audio'])
    duration = audio_duration(audio)
    chapters = [dict(chapter_number=c['chapter_number'], timestamp_seconds=c['timestamp_seconds'])
                for c in report['chapters']]
    validate_chapters(chapters, duration)
    outro = getattr(args, "outro_start", None)
    if outro is not None and not chapters[-1]['timestamp_seconds'] < outro < duration:
        raise ValueError('Outro must start after the final chapter begins and before the audio ends')
    source_hash = sha256(audio)
    if report.get('provenance', {}).get('source_sha256', source_hash) != source_hash:
        raise ValueError('Source changed since recognition; rerun chapter detection')

    segments = []
    if chapters[0]['timestamp_seconds'] > 0:
        segments.append(dict(filename='00_intro.m4b', title='Introduction', number=0,
                             start=0.0, end=chapters[0]['timestamp_seconds']))
    for index, chapter in enumerate(chapters):
        end = chapters[index + 1]['timestamp_seconds'] if index + 1 < len(chapters) else (outro if outro is not None else duration)
        number = chapter['chapter_number']
        segments.append(dict(filename=f'chapter_{number}.m4b', title=f'Chapter {number}', number=number,
                             start=chapter['timestamp_seconds'], end=end))
    if outro is not None:
        segments.append(dict(filename='outro.m4b', title='Outro', number=0, start=outro, end=duration))
    for index, segment in enumerate(segments, 1):
        segment.update(track=index, track_count=len(segments))

    identity = dict(source_sha256=source_hash, chapters=chapters, split_recipe='aac-stream-copy-bookends-v1',
                    ffmpeg_version=ffmpeg_version(), duration_seconds=duration, outro_start_seconds=outro)
    args.output.mkdir(parents=True, exist_ok=True)
    manifest_path = args.output / 'split-manifest.json'
    if manifest_path.exists():
        manifest = json.loads(manifest_path.read_text())
        if manifest['identity']['source_sha256'] != source_hash:
            raise ValueError('Output belongs to different source audio. Choose a new output directory.')
        # Verify generated files before replacing them when bookend settings change.
        for name, expected in manifest['completed'].items():
            path = checked_member(args.output, name)
            if path.exists() and sha256(path) != expected:
                raise ValueError(f'Existing output changed: {path}')
    else:
        manifest = dict(completed={}, segments={})
        if any(args.output.glob('*.m4b')):
            raise ValueError('Output contains audio without a split manifest. Choose a new directory.')
    manifest.setdefault('segments', {})
    old_identity = manifest.get('identity')
    manifest['identity'] = identity
    for segment in segments:
        path = args.output / segment['filename']
        if path.exists() and segment['filename'] not in manifest['completed']:
            raise ValueError(f'Unmanaged output exists: {path}; choose a new directory')

    def save():
        temporary = manifest_path.with_suffix('.json.tmp')
        temporary.write_text(json.dumps(manifest, indent=2) + '\n')
        temporary.replace(manifest_path)

    # A changed FFmpeg build must not reuse outputs generated by the old build.
    if old_identity and old_identity.get('ffmpeg_version') != identity['ffmpeg_version']:
        manifest['segments'] = {}
    save()
    for segment in segments:
        name = segment['filename']
        destination = args.output / name
        if destination.exists() and manifest['segments'].get(name) == segment:
            continue
        temporary = args.output / f'.{name}.partial.m4b'
        if temporary.exists():
            temporary.unlink()
        subprocess.run(split_args(audio, temporary, segment['number'], segment['start'],
                                  segment['end'] - segment['start'], len(segments),
                                  title=segment['title'], track=segment['track']), check=True)
        if abs(audio_duration(temporary) - (segment['end'] - segment['start'])) > 0.15:
            raise ValueError(f'Unexpected split duration: {name}')
        temporary.replace(destination)
        manifest['completed'][name] = sha256(destination)
        manifest['segments'][name] = segment
        save()
    wanted = {segment['filename'] for segment in segments}
    for name in list(manifest['completed']):
        if name not in wanted:
            checked_member(args.output, name).unlink(missing_ok=True)
            del manifest['completed'][name]
            manifest['segments'].pop(name, None)
    save()
    print(f'Ready: {len(chapters)} chapters, {int(chapters[0]["timestamp_seconds"] > 0)} intro, '
          f'{int(outro is not None)} outro in {args.output}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    save = sub.add_parser('archive', help='Preserve approved boundaries, clips, transcripts and provenance')
    save.add_argument('report', type=Path)
    save.add_argument('--bundle', type=Path, required=True)
    save.add_argument('--splits', type=Path, required=True)
    save.add_argument('--model-snapshot', type=Path, required=True)
    save.add_argument('--scan-report', type=Path)
    split = sub.add_parser('split', help='Split a complete recognition report; safe to rerun')
    split.add_argument('report', type=Path)
    split.add_argument('--output', type=Path, required=True)
    split.add_argument('--outro-start', type=parse_timestamp, help='Absolute outro start: seconds or HH:MM:SS.mmm')
    restore = sub.add_parser('replay', help='Verify source and artifacts, regenerate and checksum every split')
    restore.add_argument('bundle', type=Path)
    restore.add_argument('--audio', type=Path, required=True)
    restore.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if args.command == 'archive':
        archive(args)
    elif args.command == 'split':
        split_report(args)
    else:
        replay(args)


if __name__ == '__main__':
    main()
