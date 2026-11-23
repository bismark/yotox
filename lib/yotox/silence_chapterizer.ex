defmodule Yotox.SilenceChapterizer do
  @moduledoc """
  Experimental chapter candidates from FFmpeg silence detection, without transcription.
  Candidates are pause ends (the next sound), not confirmed chapter announcements.
  """

  def scan(path, noise_db, min_silence, log_path \\ nil) do
    unless File.regular?(path), do: raise(ArgumentError, "Audio file not found: #{path}")

    {log, status} =
      System.cmd(
        "ffmpeg",
        [
          "-hide_banner",
          "-nostats",
          "-i",
          path,
          "-vn",
          "-af",
          "silencedetect=noise=#{noise_db}dB:d=#{min_silence}",
          "-f",
          "null",
          "-"
        ],
        stderr_to_stdout: true
      )

    if status != 0, do: raise("FFmpeg failed (#{status}):\n#{log}")
    if log_path, do: File.write!(log_path, log)
    parse_log(log)
  end

  def parse_log(log) do
    Regex.scan(~r/silence_end:\s*([\d.eE+-]+)\s*\|\s*silence_duration:\s*([\d.eE+-]+)/, log)
    |> Enum.map(fn [_, ending, duration] ->
      ending = number(ending)
      duration = number(duration)

      %{
        start_seconds: max(0.0, ending - duration),
        end_seconds: ending,
        duration_seconds: duration
      }
    end)
    |> Enum.sort_by(& &1.end_seconds)
  end

  def candidates(pauses, min_gap) do
    pauses
    |> Enum.filter(&(&1.duration_seconds >= min_gap))
    |> Enum.map(&Map.put(&1, :timestamp_seconds, &1.end_seconds))
  end

  @doc "Compare candidates with reference chapters using maximum ordered, one-to-one matches."
  def evaluate(candidates, references, tolerance) do
    candidates = Enum.sort_by(candidates, & &1.timestamp_seconds)
    references = Enum.sort_by(references, &elem(&1, 1))
    {matches, missed, extra} = match(candidates, references, tolerance, [], [], [])

    %{
      matched: length(matches),
      reference_count: length(references),
      candidate_count: length(candidates),
      recall: ratio(length(matches), length(references)),
      precision: ratio(length(matches), length(candidates)),
      matches: Enum.reverse(matches),
      missed_chapters: Enum.reverse(missed),
      extra_timestamps: Enum.reverse(extra)
    }
  end

  defp match([], refs, _, matches, missed, extra),
    do: {matches, Enum.reverse(Enum.map(refs, &elem(&1, 0))) ++ missed, extra}

  defp match(candidates, [], _, matches, missed, extra),
    do: {matches, missed, Enum.reverse(Enum.map(candidates, & &1.timestamp_seconds)) ++ extra}

  defp match(
         [candidate | rest] = candidates,
         [{chapter, seconds} | refs] = references,
         tolerance,
         matches,
         missed,
         extra
       ) do
    time = candidate.timestamp_seconds

    cond do
      time < seconds - tolerance ->
        match(rest, references, tolerance, matches, missed, [time | extra])

      time > seconds + tolerance ->
        match(candidates, refs, tolerance, matches, [chapter | missed], extra)

      true ->
        result = %{
          chapter: chapter,
          reference_seconds: seconds,
          candidate_seconds: time,
          offset_seconds: time - seconds
        }

        match(rest, refs, tolerance, [result | matches], missed, extra)
    end
  end

  defp ratio(_, 0), do: 0.0
  defp ratio(n, total), do: n / total

  defp number(text) do
    {value, ""} = Float.parse(text)
    value
  end
end
