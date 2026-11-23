defmodule Mix.Tasks.Yotox.ChapterizeBook do
  use Mix.Task

  @shortdoc "Find, confirm and split audiobook chapters with one command"
  @moduledoc """
      mix yotox.chapterize_book AUDIO --output-dir DIRECTORY --expected-chapters 80

  Scans pauses, confirms announcements using local Parakeet, retries missing
  chapter numbers, and stream-copies the chapter audio. No Yoto login or uploads.
  Rerunning reuses transcripts and verifies finished splits. Original audio stays intact.

  Options:
    --output-dir PATH       Required destination for chapter_N.m4b and analysis
    --expected-chapters N   Expected continuous chapter sequence 1..N (recommended)
    --min-gap 1.5           Minimum initial pause length in seconds
    --noise-db -35.0        FFmpeg silence threshold
    --retry-limit 200       Maximum extra recognition clips for missing chapters
    --python PATH          Python in an existing parakeet-mlx environment (auto-detected)
    --model-cache PATH     Override Parakeet's model cache
    --outro-start TIME     Absolute start of closing credits (seconds or HH:MM:SS.mmm)
    --split-only           Reuse the saved recognition report; update splits only

  Refuses to split if chapters are missing or numbers restart. Split multipart
  works separately for now. Without an expected count, a missing final chapter
  cannot be detected. Review clips and reports are kept in DIRECTORY/.chapterize/.
  """

  def run(args) do
    {opts, paths, invalid} =
      OptionParser.parse(args,
        strict: [
          output_dir: :string,
          expected_chapters: :integer,
          min_gap: :float,
          noise_db: :float,
          retry_limit: :integer,
          python: :string,
          model_cache: :string,
          outro_start: :string,
          split_only: :boolean
        ]
      )

    if invalid != [] or length(paths) != 1 or !opts[:output_dir],
      do:
        Mix.raise(
          "Use mix yotox.chapterize_book AUDIO --output-dir DIRECTORY [--expected-chapters N]"
        )

    [audio] = paths
    audio = Path.expand(audio)
    unless File.regular?(audio), do: Mix.raise("Audio file not found: #{audio}")
    output = Path.expand(opts[:output_dir])
    work = Path.join(output, ".chapterize")
    File.mkdir_p!(work)
    scan = Path.join(work, "silence.json")
    confirmed = Path.join(work, "confirmed.json")

    if opts[:split_only] do
      unless File.regular?(confirmed),
        do:
          Mix.raise("No saved recognition report at #{confirmed}; run without --split-only first")

      report = confirmed |> File.read!() |> Jason.decode!()

      unless Path.expand(report["audio"]) == audio,
        do: Mix.raise("Saved recognition report belongs to a different audio path")

      Mix.shell().info("Using saved chapter recognition…")
    else
      Mix.shell().info("1/3 Finding pauses…")

      Mix.Task.run("yotox.chapterize", [
        audio,
        "--output",
        scan,
        "--noise-db",
        to_string(Keyword.get(opts, :noise_db, -35.0))
      ])

      Mix.shell().info("2/3 Confirming chapter announcements with Parakeet…")

      confirmation = [
        scan,
        "--output",
        confirmed,
        "--work-dir",
        Path.join(work, "probes"),
        "--min-gap",
        to_string(Keyword.get(opts, :min_gap, 1.5)),
        "--retry-limit",
        to_string(Keyword.get(opts, :retry_limit, 200))
      ]

      confirmation =
        Enum.reduce([:expected_chapters, :python, :model_cache], confirmation, fn key,
                                                                                  arguments ->
          case opts[key] do
            nil ->
              arguments

            value ->
              arguments ++
                ["--" <> String.replace(Atom.to_string(key), "_", "-"), to_string(value)]
          end
        end)

      Mix.Task.run("yotox.chapterize_confirm", confirmation)
    end

    Mix.shell().info("3/3 Checking and splitting audio…")
    script = Path.expand("../../../scripts/chapterize_artifacts.py", __DIR__)

    python =
      System.find_executable("python3") || Mix.raise("python3 is required for audio splitting")

    split_args = [script, "split", confirmed, "--output", output]

    split_args =
      if opts[:outro_start],
        do: split_args ++ ["--outro-start", opts[:outro_start]],
        else: split_args

    {_, status} =
      System.cmd(python, split_args,
        into: IO.stream(),
        stderr_to_stdout: true
      )

    if status != 0,
      do:
        Mix.raise("Splitting stopped. Review #{confirmed}; finished work is retained for retry.")
  end
end
