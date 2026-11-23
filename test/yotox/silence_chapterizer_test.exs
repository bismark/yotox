defmodule Yotox.SilenceChapterizerTest do
  use ExUnit.Case, async: true
  alias Yotox.SilenceChapterizer, as: Chapterizer

  test "parses completed pauses, ignores unfinished silence and unrelated FFmpeg output" do
    log = """
    Duration: 00:10:00.00
    [silencedetect @ 123] silence_start: 0
    [silencedetect @ 123] silence_end: 2.5 | silence_duration: 2.5
    [silencedetect @ 123] silence_start: 10
    [silencedetect @ 123] silence_end: 11.25 | silence_duration: 1.25
    [silencedetect @ 123] silence_start: 599
    """

    pauses = Chapterizer.parse_log(log)
    assert length(pauses) == 2
    assert [%{timestamp_seconds: 2.5, start_seconds: start}] = Chapterizer.candidates(pauses, 2.0)
    assert start == 0.0
  end

  test "evaluation does not reuse one candidate for two references" do
    candidates = Enum.map([1.0, 10.0, 30.0], &%{timestamp_seconds: &1})
    result = Chapterizer.evaluate(candidates, [{1, 10.5}, {2, 11.0}, {3, 31.0}], 1.0)
    assert result.matched == 2
    assert result.missed_chapters == [2]
    assert result.extra_timestamps == [1.0]
    assert result.precision == 2 / 3
  end

  test "empty candidates report all missing references" do
    result = Chapterizer.evaluate([], [{1, 10.0}, {2, 20.0}], 2.0)
    assert result.missed_chapters == [1, 2]
    assert result.recall == 0.0
  end
end
