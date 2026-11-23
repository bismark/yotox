defmodule Yotox.ChapterIconTest do
  use ExUnit.Case, async: true
  alias Yotox.ChapterIcon

  test "renders valid 16×16 RGBA PNGs with visible text and transparent backgrounds" do
    for number <- [1, 9, 10, 44, 99, 100, 999] do
      assert <<137, 80, 78, 71, 13, 10, 26, 10, rest::binary>> = ChapterIcon.png(number)
      chunks = chunks(rest)
      assert {"IHDR", <<16::32, 16::32, 8, 6, 0, 0, 0>>} in chunks
      {"IDAT", data} = List.keyfind(chunks, "IDAT", 0)
      scanlines = :zlib.uncompress(data)
      assert byte_size(scanlines) == 16 * 65
      rows = for <<0, row::binary-size(64) <- scanlines>>, do: row
      assert length(rows) == 16
      pixels = for row <- rows, <<rgba::binary-size(4) <- row>>, do: rgba
      assert <<0, 0, 0, 0>> in pixels
      assert Enum.count(Enum.uniq(pixels), &match?(<<_, _, _, 255>>, &1)) == 2
      assert Enum.uniq(pixels) |> length() == 3
    end

    refute ChapterIcon.png(1) == ChapterIcon.png(2)
    for n <- [0, 1000, "1"], do: assert_raise(ArgumentError, fn -> ChapterIcon.png(n) end)
  end

  test "cycles distinct chapter colors deterministically through the palette" do
    colors =
      for n <- 1..12 do
        <<_signature::binary-size(8), rest::binary>> = ChapterIcon.png(n)
        {"IDAT", data} = List.keyfind(chunks(rest), "IDAT", 0)
        raw = :zlib.uncompress(data)
        # The label always starts with C at the same pixel, independent of number width.
        binary_part(raw, 1, 4)
      end

    assert length(Enum.uniq(colors)) == 12
    assert ChapterIcon.png(41) == ChapterIcon.png(41)
  end

  test "uses book chapter numbers, including uncleaned titles, without guessing from position" do
    assert ChapterIcon.number("Chapter 41: Return To Jupiters Crossing") == 41
    assert ChapterIcon.number("chapter 1_Heather And Picket Catch A Star") == 1
    assert ChapterIcon.number("Chapter 002") == 2

    for title <- ["Intro Credits", "Prologue", "Track 1", "Chapter 1a", "Chapter 1000", nil] do
      assert ChapterIcon.number(title) == nil
    end
  end

  defp chunks(<<>>), do: []

  defp chunks(<<size::32, type::binary-size(4), rest::binary>>) do
    <<data::binary-size(size), crc::32, rest::binary>> = rest
    assert :erlang.crc32(type <> data) == crc
    [{type, data} | chunks(rest)]
  end
end
