defmodule Yotox.MommaBearAudio do
  def download_list(url) do
    %{"content" => %{"rendered" => rendered}} = Req.get!(url).body
    parsed = Floki.parse_document!(rendered)

    links =
      parsed
      |> Floki.find("h1 a[href=^=\"https://mommabearaudio.com\"]")
      |> Floki.attribute("href")

    _slugs =
      Enum.map(
        links,
        &(URI.parse(&1) |> Map.fetch!(:path) |> Path.basename() |> String.trim_trailing("-2"))
      )

    base_path = Path.join("dumps", "mommabear-audio")

    File.ls!(base_path)
    |> Enum.filter(&File.dir?(Path.join(base_path, &1)))
    |> Enum.map(fn slug ->
      [_, rem] = String.split(slug, "_", parts: 2)
      rem
    end)
  end

  @path "downloads/mommabearaudio.txt"

  def download_all do
    File.stream!(@path)
    |> Stream.map(&String.trim(&1))
    |> Task.async_stream(&download_card/1, max_concurrency: 2, timeout: 60_000)
    |> Stream.run()
  end

  def download_card(url) do
    slug =
      url |> URI.parse() |> Map.fetch!(:path) |> Path.basename() |> String.trim_trailing("-2")

    parsed = Req.get!(url).body |> Floki.parse_document!()

    # Get the dropbox link that contains the transcript PDF
    dropbox_link =
      parsed
      |> Floki.find("a[href^=\"https://www.dropbox.com\"]")
      |> Enum.find(
        &(Floki.text(&1) in [
            "Transcript and MYO Label",
            "MAP-TRANSCRIPT-MYO LABEL",
            "Transcript, MYO Label  and printable Download Link Only"
          ])
      )
      |> Floki.attribute("href")
      |> hd()
      |> URI.parse()
      |> then(fn %URI{} = uri -> %{uri | query: "dl=1"} end)
      |> URI.to_string()

    base_path = Path.join(["dumps", "mommabear_audio", slug])

    File.mkdir_p!(base_path)

    path = Path.join(base_path, "transcript.zip")
    Req.get!(dropbox_link, into: File.stream!(path))

    parsed
    |> Floki.find("a[href^=\"https://share.yoto.co\"]")
    |> Floki.attribute("href")
    |> hd()
    |> Yotox.dump_card_from_url(extra_path: "mommabear_audio", slug: slug, full_backup?: true)
  end

  def import_dumped_card(_slug) do
  end
end
