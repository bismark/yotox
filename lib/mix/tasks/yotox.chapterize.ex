defmodule Mix.Tasks.Yotox.Chapterize do
  use Mix.Task
  alias Yotox.SilenceChapterizer

  @shortdoc "Find experimental chapter candidates using silence only (no app startup)"
  @moduledoc """
      mix yotox.chapterize AUDIO --output /tmp/chapters.json

  Options:
    --noise-db -35          Silence volume threshold in dB
    --min-silence 0.5       Shortest pause to collect, in seconds
    --min-gap 2.0           Shortest pause selected as a candidate
    --reference PATH       Optional Audacity-style Chapter N labels for evaluation
    --tolerance 2.0         Maximum reference timing error in seconds
    --silence-log PATH     Reuse an existing FFmpeg log instead of scanning
    --save-silence-log PATH Save the scan for later threshold experiments
    --output PATH          JSON report (default: /tmp/yotox-chapterize.json)

  Also writes PATH.labels.txt for listening/review in Audacity. Reports contain
  candidates only; this task does not split or alter the source audio. With a
  reference, prints a gap-threshold sweep to expose missed chapters and false positives.
  """

  def run(args) do
    {opts, paths, invalid} =
      OptionParser.parse(args,
        strict: [
          noise_db: :float,
          min_silence: :float,
          min_gap: :float,
          reference: :string,
          tolerance: :float,
          silence_log: :string,
          save_silence_log: :string,
          output: :string
        ]
      )

    if invalid != [] or length(paths) != 1,
      do: Mix.raise("Expected AUDIO and valid options. See mix help yotox.chapterize")

    [audio] = paths
    noise = Keyword.get(opts, :noise_db, -35.0)
    minimum = Keyword.get(opts, :min_silence, 0.5)
    gap = Keyword.get(opts, :min_gap, 2.0)
    tolerance = Keyword.get(opts, :tolerance, 2.0)
    output = Keyword.get(opts, :output, "/tmp/yotox-chapterize.json")

    if minimum <= 0 or gap < minimum or tolerance < 0 or noise >= 0,
      do:
        Mix.raise("Require noise-db < 0, min-silence > 0, min-gap >= min-silence, tolerance >= 0")

    pauses =
      case opts[:silence_log] do
        nil -> SilenceChapterizer.scan(audio, noise, minimum, opts[:save_silence_log])
        path -> path |> File.read!() |> SilenceChapterizer.parse_log()
      end

    candidates = SilenceChapterizer.candidates(pauses, gap)

    report = %{
      audio: Path.expand(audio),
      experimental: true,
      settings: %{noise_db: noise, min_silence: minimum, min_gap: gap, tolerance: tolerance},
      silence_log: opts[:silence_log],
      pauses: pauses,
      candidates: candidates
    }

    report =
      if opts[:reference] do
        refs = opts[:reference] |> File.read!() |> Yotox.VttParser.parse_chapter_list()
        if refs == [], do: Mix.raise("Reference contains no Chapter N labels")

        sweep =
          [minimum, 1.0, 1.5, 2.0, 2.5, 3.0, 4.0, 5.0]
          |> Enum.filter(&(&1 >= minimum))
          |> Enum.uniq()
          |> Enum.sort()
          |> Enum.map(fn threshold ->
            evaluation =
              SilenceChapterizer.evaluate(
                SilenceChapterizer.candidates(pauses, threshold),
                refs,
                tolerance
              )

            Mix.shell().info(
              "Gap >= #{threshold}s: #{evaluation.candidate_count} candidates, #{evaluation.matched}/#{length(refs)} chapters matched"
            )

            %{min_gap: threshold, evaluation: evaluation}
          end)

        Map.merge(report, %{
          evaluation: SilenceChapterizer.evaluate(candidates, refs, tolerance),
          sweep: sweep
        })
      else
        report
      end

    File.write!(output, Jason.encode!(report, pretty: true))

    labels =
      Enum.map_join(candidates, "\n", fn candidate ->
        "#{candidate.timestamp_seconds}\t#{candidate.timestamp_seconds}\tPause #{Float.round(candidate.duration_seconds, 2)}s"
      end)

    File.write!(output <> ".labels.txt", labels <> "\n")

    Mix.shell().info(
      "Collected #{length(pauses)} pauses; selected #{length(candidates)} candidates. Report: #{output}"
    )
  end
end
