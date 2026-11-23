defmodule Yotox.VttParser do
  @moduledoc """
  Parser for Parakeet VTT files with highlight-words formatting.
  Extracts chapter timestamps by finding when "Chapter N" first appears.
  """

  @doc """
  Parses a VTT file and extracts chapter start timestamps.

  Returns a list of maps with :chapter_number and :timestamp keys.
  """
  def extract_chapters(vtt_path) do
    vtt_path
    |> File.read!()
    |> parse_cues()
    |> find_chapter_starts()
  end

  def parse_cues(content) do
    content
    |> String.split("\n\n")
    |> Enum.flat_map(&parse_cue/1)
  end

  defp parse_cue(block) do
    lines = String.split(block, "\n", trim: true)

    case lines do
      [timestamp_line, text | _rest] ->
        case parse_timestamp_line(timestamp_line) do
          {:ok, start_ts, end_ts} ->
            [%{start: start_ts, end: end_ts, text: text}]

          :error ->
            []
        end

      _ ->
        []
    end
  end

  defp parse_timestamp_line(line) do
    case Regex.run(~r/^(\d{2}:\d{2}:\d{2}\.\d{3})\s*-->\s*(\d{2}:\d{2}:\d{2}\.\d{3})/, line) do
      [_, start_ts, end_ts] -> {:ok, start_ts, end_ts}
      _ -> :error
    end
  end

  def find_chapter_starts(cues) do
    cues
    |> Enum.filter(&chapter_start?/1)
    |> Enum.map(&extract_chapter_info/1)
    |> Enum.uniq_by(& &1.chapter_number)
  end

  @word_numbers %{
    "one" => 1,
    "two" => 2,
    "three" => 3,
    "four" => 4,
    "five" => 5,
    "six" => 6,
    "seven" => 7,
    "eight" => 8,
    "nine" => 9,
    "ten" => 10,
    "eleven" => 11,
    "twelve" => 12,
    "thirteen" => 13,
    "fourteen" => 14,
    "fifteen" => 15,
    "sixteen" => 16,
    "seventeen" => 17,
    "eighteen" => 18,
    "nineteen" => 19,
    "twenty" => 20,
    "thirty" => 30,
    "forty" => 40,
    "fifty" => 50,
    "sixty" => 60,
    "seventy" => 70,
    "eighty" => 80,
    "ninety" => 90
  }

  defp chapter_start?(cue) do
    # The chapter starts when the first letter(s) of "Chapter"/"CHAPTER" are highlighted
    Regex.match?(~r/<b>C[Hh]?<\/b>[Hh]?[Aa][Pp][Tt][Ee][Rr]/, cue.text)
  end

  defp extract_chapter_info(cue) do
    clean_text = strip_tags(cue.text)

    cond do
      match = Regex.run(~r/[Cc][Hh][Aa][Pp][Tt][Ee][Rr]\s+(\d+)/, clean_text) ->
        [_, number] = match
        %{chapter_number: String.to_integer(number), timestamp: cue.start}

      match =
          Regex.run(~r/[Cc][Hh][Aa][Pp][Tt][Ee][Rr]\s+([a-zA-Z]+(?:\s+[a-zA-Z]+)?)/, clean_text) ->
        [_, word_num] = match
        %{chapter_number: parse_word_number(word_num), timestamp: cue.start}

      true ->
        %{chapter_number: nil, timestamp: cue.start}
    end
  end

  defp parse_word_number(words) do
    words
    |> String.downcase()
    |> String.split()
    |> Enum.reduce(0, fn word, acc ->
      case Map.get(@word_numbers, word) do
        nil -> acc
        n -> acc + n
      end
    end)
    |> case do
      0 -> nil
      n -> n
    end
  end

  defp strip_tags(text) do
    Regex.replace(~r/<\/?b>/, text, "")
  end

  @doc """
  Parses a chapter list in format:
  0.000000    0.000000    Introduction
  24.163914    24.163914    Chapter 1
  ...
  """
  def parse_chapter_list(text) do
    text
    |> String.split("\n", trim: true)
    |> Enum.flat_map(fn line ->
      case Regex.run(~r/^([\d.]+)\s+[\d.]+\s+Chapter\s+(\d+)/, line) do
        [_, seconds, num] ->
          [{String.to_integer(num), String.to_float(seconds)}]

        _ ->
          []
      end
    end)
  end

  def timestamp_to_ms(timestamp) do
    [time, ms] = String.split(timestamp, ".")
    [h, m, s] = String.split(time, ":") |> Enum.map(&String.to_integer/1)
    (h * 3600 + m * 60 + s) * 1000 + String.to_integer(ms)
  end

  def ms_to_timestamp(ms) do
    total_seconds = div(ms, 1000)
    milliseconds = rem(ms, 1000)
    hours = div(total_seconds, 3600)
    minutes = div(rem(total_seconds, 3600), 60)
    seconds = rem(total_seconds, 60)

    :io_lib.format("~2..0B:~2..0B:~2..0B.~3..0B", [hours, minutes, seconds, milliseconds])
    |> IO.iodata_to_binary()
  end

  @doc """
  Splits an m4b file into separate chapter files.
  Output files are named chapter_1.m4b, chapter_2.m4b, etc.

  `chapters` is a list of {chapter_number, start_seconds} tuples.
  """
  def split_m4b(m4b_path, chapters, output_dir) do
    File.mkdir_p!(output_dir)

    chapters =
      chapters
      |> Enum.map(fn {n, secs} ->
        %{chapter_number: n, timestamp: ms_to_timestamp(trunc(secs * 1000))}
      end)

    chapters_with_end = add_end_times(chapters, m4b_path)

    Enum.each(chapters_with_end, fn %{
                                      chapter_number: n,
                                      timestamp: start_ts,
                                      end_timestamp: end_ts
                                    } ->
      output_path = Path.join(output_dir, "chapter_#{n}.m4b")

      args = [
        "-i",
        m4b_path,
        "-ss",
        start_ts,
        "-to",
        end_ts,
        "-c",
        "copy",
        "-y",
        output_path
      ]

      IO.puts("Extracting chapter #{n}: #{start_ts} -> #{end_ts}")
      System.cmd("ffmpeg", args, stderr_to_stdout: true)
    end)

    :ok
  end

  defp add_end_times(chapters, m4b_path) do
    duration = get_duration(m4b_path)

    chapters
    |> Enum.with_index()
    |> Enum.map(fn {chapter, idx} ->
      end_ts =
        case Enum.at(chapters, idx + 1) do
          nil -> duration
          next -> next.timestamp
        end

      Map.put(chapter, :end_timestamp, end_ts)
    end)
  end

  defp get_duration(m4b_path) do
    {output, 0} =
      System.cmd("ffprobe", [
        "-v",
        "error",
        "-show_entries",
        "format=duration",
        "-of",
        "default=noprint_wrappers=1:nokey=1",
        "-sexagesimal",
        m4b_path
      ])

    output
    |> String.trim()
    |> String.replace(~r/(\d{2}:\d{2}:\d{2}\.\d{3}).*/, "\\1")
  end
end
