# Audiobook chapterization

## One-command workflow

From the repo directory:

```bash
mix yotox.chapterize_book "$HOME/Downloads/The Wild Robot.m4b" \
  --output-dir "$HOME/Downloads/Wild Robot chapterized" \
  --expected-chapters 80
```

This scans the original audio, confirms chapter announcements with local Parakeet,
retries missing numbers, and writes an intro plus checked `chapter_1.m4b` through `chapter_80.m4b`.
No old chapter list, reference labels, manually generated VTT, or agent is needed.
The original file is untouched and no audio is uploaded. The existing local
`parakeet-mlx` installation is required; the model downloads automatically on
first use.

Rerun the same command after an interruption: transcripts are cached, completed
splits are checksum-verified and reused. If chapter numbers are missing or restart,
the tool stops before splitting and points to the report. The expected chapter
count is recommended so it can detect a missing final chapter. For now, process
multipart works with numbering restarts as separate books.

The output directory contains the audio, `split-manifest.json`, and a `.chapterize/`
folder with the pause report, recognition report, and review clips/transcripts.
The default model is pinned to commit
`ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15`; recognition uses explicit greedy decoding,
bfloat16 and a per-clip seed. Cache keys include source content, model revision,
code, package versions, and FFmpeg build. Moving identical audio does not invalidate
its content identity. Changing its bytes does.

Run `mix help yotox.chapterize_book` for tuning and interpreter/cache options.

### Introduction and closing credits

Audio before the first detected chapter is preserved by default as `00_intro.m4b`
(title: Introduction). Chapter filenames keep their book chapter numbers; track
metadata places the intro first, followed by chapters in order.

Set an optional absolute outro boundary when you know where the closing credits
begin. `--outro-start` accepts seconds, `MM:SS`, or `HH:MM:SS.mmm` and must fall
between the last chapter's start and the end of the source. The last chapter ends
there, and `outro.m4b` contains the remainder. Without this option, the last chapter
continues to the source's end.

For example, if listening shows the closing credits start at 04:13:20:

```bash
mix yotox.chapterize_book "$HOME/Downloads/The Wild Robot.m4b" \
  --output-dir "$HOME/Downloads/Wild Robot chapterized" \
  --split-only --outro-start 04:13:20
```

`--split-only` reuses that output directory's saved chapter report, without running
silence detection or Parakeet again. It requires an earlier completed recognition
pass. Omit `--split-only` when generating a new book. The example timestamp is
illustrative; it is not a verified Wild Robot closing-credit boundary.

You can adjust the outro by rerunning the same command with a different timestamp.
Generated files are verified before replacement; edited/unmanaged files are never
overwritten. Omit `--outro-start` on a subsequent split-only run to put the remainder
back into the final chapter and remove the previously generated separate outro.

## Silence-only experiments

Find chapter candidates using the existing FFmpeg dependency. No speech recognition,
new packages, application startup, uploads, or source audio changes are involved.

```bash
mix yotox.chapterize "$HOME/Downloads/The Wild Robot.m4b" \
  --reference chapters.txt \
  --save-silence-log /tmp/wild-robot-silence.log \
  --output /tmp/wild-robot-chapters.json
```

The JSON report includes every detected pause, the selected candidates, and optional
reference comparisons. The accompanying `.json.labels.txt` file can be imported
as labels in Audacity for listening and review. Candidate timestamps are the end
of each pause: the next sound may be a chapter announcement, music, or narration.
These are unconfirmed candidates. Introduction/outro tracks are added by the final split stage.

Defaults: silence below -35 dB for at least 0.5 seconds; select pauses lasting at
least 2 seconds. Tune `--noise-db`, `--min-silence`, and `--min-gap` per recording.
There is no universal pause length that separates chapters from paragraph breaks.

Reuse the saved log to experiment without decoding the book again:

```bash
mix yotox.chapterize "$HOME/Downloads/The Wild Robot.m4b" \
  --silence-log /tmp/wild-robot-silence.log --min-gap 1.5 \
  --reference chapters.txt --output /tmp/wild-robot-candidates.json
```

When reusing a log, use the same audio, `--noise-db`, and `--min-silence` as its
original scan. Changing those settings requires a fresh scan; the log cannot
recover pauses below its original minimum duration.

## Wild Robot baseline

Compared with the 80 saved chapter labels in `chapters.txt`, using ordered,
one-to-one matches within two seconds of the reference:

| Minimum pause | Candidates | Matched chapters | Extra candidates |
| --- | ---: | ---: | ---: |
| 0.5 seconds | 3823 | 79 / 80 | 3744 |
| 1.0 seconds | 740 | 79 / 80 | 661 |
| 1.5 seconds | 151 | 76 / 80 | 75 |
| 2.0 seconds | 75 | 72 / 80 | 3 |

These scores measure agreement with saved labels, not independently verified
spoken-word boundaries. The two-second setting misses chapters 1, 2, 3, 5, 76,
77, 78, and 80. Even at 0.5 seconds, chapter 1 has no matching candidate.
Do not force the output to a known chapter count by taking the longest N pauses.

The confirmation pass below transcribes short clips around candidate boundaries
and uses chapter-number order to identify gaps for targeted retries.
For multi-part works, retain ordered chapters and part boundaries rather than
deduplicating globally by chapter number. Music-backed recordings may need voice
activity detection rather than an amplitude threshold.

## Confirm candidates with Parakeet

The confirmation runner uses the existing `parakeet-mlx` Python environment. It
loads one model for the whole run, keeps 16 kHz mono WAV review clips, and caches
transcription JSON by source path, size, modification time, model, and clip range.
It never modifies the source audio. The first run downloads the model to
`/tmp/yotox-parakeet-models`; use `--model-cache` and `--work-dir` for persistent
locations if desired. The model requires the Mac GPU and may need to run outside
an execution sandbox that blocks Metal access.

```bash
# Smoke test: opening plus five candidates; no retry pass.
mix yotox.chapterize_confirm /tmp/wild-robot-chapters.json \
  --limit 5 --expected-chapters 80 --reference chapters.txt \
  --output /tmp/wild-robot-smoke.json

# Full pass: 1.5-second pauses, plus up to 200 shorter-pause retries in gaps.
mix yotox.chapterize_confirm /tmp/wild-robot-chapters.json \
  --expected-chapters 80 --reference chapters.txt \
  --output /tmp/wild-robot-confirmed.json
```

Use the actual report path generated in the scan step. The task locates the Python
interpreter beside the installed `parakeet-mlx` executable, including uv symlinks.
Override with `--python /path/to/parakeet/environment/bin/python` if needed.
To see all options, pass `--help` after the task name.

Each initial probe is 12 seconds, starting two seconds before the pause ends.
A separate 45-second opening probe handles credits and a first chapter without a
long pause. The recognizer finds `Chapter N` with digits, English number words,
or Roman numerals in the word/subword timestamps. It accepts announcements within
four seconds of the candidate (anywhere in the opening probe), then converts
those token timestamps back to book time. Overlapping probes of the same nearby
announcement are merged; later numbering restarts are preserved and flagged.

Missing-number retries probe shorter pauses between surrounding detected chapter
numbers, longest pauses first, with a default budget of 200 clips. This is not a
full transcription fallback and cannot recover a boundary without a candidate
pause outside the opening. Re-running with the same inputs reuses finished
transcripts even if a previous run was interrupted. A subsequent run can extend
the retry budget. Clips are retained for direct listening.

`--expected-chapters 80` means one continuous sequence 1–80. Omit it for multipart
books. Numbering restarts/out-of-order detections disable automatic retries and
appear as sequence warnings; multipart TOC matching is not implemented yet.
Without an expected count, missing chapters are checked only up to the highest
detected number, so a missing final chapter cannot be inferred.

The result includes:

- `chapters`: recognized announcements with absolute word timestamps, clip paths,
  clip start offsets, transcript paths, and detection phase.
- `rejected_candidates`: clips without a nearby recognized chapter announcement.
- `missing_numbers` and `sequence_warnings`: unresolved issues for review.
- `stats`: elapsed time, fresh/cached clips, and recognition input duration.
- `evaluation`: optional identity-and-timing comparison with reference labels.

References are used only for evaluation, never to choose or fabricate detections.
These are experimental recognition results: dialogue can mention chapters and
speech recognition can misread announcements. Review the clips and warnings
before using the accompanying `.labels.txt` file to split audio. Silence-only
and confirmed labels are deliberately separate outputs.

Offline parser/retry tests require no model:

```bash
python3 -m unittest discover -s test -p '*_test.py'
mix test --no-start
```

### Wild Robot confirmation result

The full test recognized all 80 chapter announcements within two seconds of the
saved reference labels, with no extra detections or sequence warnings. It used
151 initial silence candidates, a 45-second opening probe, and five dynamically
chosen retry clips. That is 157 clips and at most 31 minutes 57 seconds of
recognition input, compared with the full 4-hour 15-minute recording. This is a
single-book benchmark against existing labels, not a guarantee for other books.
A cached rerun reproduced all 80 matches without loading the model or decoding
any clips. `total_probe_seconds` includes cached probes; `recognition_input_seconds`
counts only fresh transcription work in that invocation.
