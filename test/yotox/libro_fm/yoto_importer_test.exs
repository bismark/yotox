defmodule Yotox.LibroFM.YotoImporterTest do
  use ExUnit.Case, async: true

  alias Yotox.LibroFM.YotoImporter

  test "invalid upload concurrency fails before authentication or source preparation" do
    for concurrency <- [0, 9, "3", nil] do
      assert_raise ArgumentError, ~r/upload-concurrency/, fn ->
        YotoImporter.import(source_dir: "/unused", upload_concurrency: concurrency)
      end
    end
  end

  test "track titles clean publisher separators and chapter labels" do
    for {raw, expected} <- [
          {"intro_credits", "Intro Credits"},
          {"prologue", "Prologue"},
          {"chapter 1_Heather And Picket Catch A Star",
           "Chapter 1: Heather And Picket Catch A Star"},
          {"chapter 2_Home In The Hollow", "Chapter 2: Home In The Hollow"},
          {"outro_credits", "Outro Credits"},
          {"  chapter 5_Eastern Winds  ", "Chapter 5: Eastern Winds"},
          {"Chapter 1: Heather And Picket Catch A Star",
           "Chapter 1: Heather And Picket Catch A Star"},
          {"NASA and iPhone: A Follow-up", "NASA and iPhone: A Follow-up"},
          {"1984", "1984"}
        ] do
      assert YotoImporter.normalize_track_title(raw) == expected
      assert YotoImporter.normalize_track_title(expected) == expected
    end
  end

  test "normalize_url handles protocol-relative URLs" do
    assert YotoImporter.normalize_url("//covers.libro.fm/978123.jpg") ==
             "https://covers.libro.fm/978123.jpg"
  end

  test "extract_cover_url prefers cover_url entries" do
    payload = %{
      "data" => %{
        "audiobook" => %{
          "cover_url" => "//covers.libro.fm/978123_1120.jpg"
        }
      },
      "images" => [
        %{"url" => "https://cdn.example.com/other.png"}
      ]
    }

    assert YotoImporter.extract_cover_url(payload) ==
             "https://covers.libro.fm/978123_1120.jpg"
  end

  test "extract_download_urls finds audio and zip assets and excludes image URLs" do
    payload = %{
      "purchase" => %{
        "downloads" => [
          %{"download_url" => "https://cdn.example.com/book.zip"},
          %{"track_url" => "https://cdn.example.com/chapter-01.mp3"},
          %{"cover_url" => "https://cdn.example.com/cover.jpg"}
        ]
      }
    }

    urls = YotoImporter.extract_download_urls(payload)

    assert "https://cdn.example.com/book.zip" in urls
    assert "https://cdn.example.com/chapter-01.mp3" in urls
    refute Enum.any?(urls, &String.ends_with?(&1, ".jpg"))
  end
end
