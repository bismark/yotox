defmodule Mix.Tasks.Yotox.SetFormat do
  use Mix.Task

  alias Yotox.{API, Auth}

  @shortdoc "Corrects the declared audio format on an existing MYO playlist"
  @moduledoc """
  Sets the format of all uploaded audio tracks to a known codec. Verify the
  actual codec first; this changes metadata and does not convert audio.

      mix yotox.set_format CARD_ID opus --dry-run
      mix yotox.set_format CARD_ID opus

  Retains audio references, titles, artwork, order, and playback settings.
  Refuses streaming audio because this command is for uploaded MYO audio.
  """

  @formats ~w(mp3 aac alac flac pcm_s16le opus ogg x-m4a wav aiff mpeg)

  @impl true
  def run(args) do
    {opts, rest, invalid} = OptionParser.parse(args, strict: [dry_run: :boolean])

    unless invalid == [] and match?([_, _], rest) do
      Mix.raise("Usage: mix yotox.set_format CARD_ID FORMAT [--dry-run]")
    end

    [card_id, format] = rest
    unless format in @formats, do: Mix.raise("Unsupported audio format: #{inspect(format)}")

    {:ok, _} = Application.ensure_all_started(:req)
    auth = Auth.load()
    card = API.get_card(auth, card_id, playable: false).body |> Map.fetch!("card")
    unless card["cardId"] == card_id, do: Mix.raise("Yoto returned a different card ID")

    {chapters, changes} =
      card["content"]["chapters"]
      |> Enum.with_index(1)
      |> Enum.map_reduce([], fn {chapter, chapter_index}, changes ->
        {tracks, changes} =
          chapter["tracks"]
          |> Enum.with_index(1)
          |> Enum.map_reduce(changes, fn {track, track_index}, changes ->
            if track["type"] == "audio" do
              unless is_binary(track["trackUrl"]) and
                       String.starts_with?(track["trackUrl"], "yoto:#") do
                Mix.raise(
                  "Entry #{chapter_index}, track #{track_index} is not uploaded MYO audio"
                )
              end

              if track["format"] == format do
                {track, changes}
              else
                change =
                  "Entry #{chapter_index}, track #{track_index}: " <>
                    "#{inspect(track["format"])} → #{inspect(format)}"

                {Map.put(track, "format", format), changes ++ [change]}
              end
            else
              {track, changes}
            end
          end)

        {Map.put(chapter, "tracks", tracks), changes}
      end)

    Enum.each(changes, fn change -> Mix.shell().info(change) end)

    cond do
      changes == [] ->
        Mix.shell().info("Formats already match; no changes saved.")

      opts[:dry_run] ->
        Mix.shell().info("Preview only; #{length(changes)} format changes. No changes saved.")

      true ->
        payload =
          card
          |> Map.take(~w(cardId title slug content metadata))
          |> put_in(["content", "chapters"], chapters)

        API.update_card(auth, payload)
        Mix.shell().info("Updated #{length(changes)} track formats on playlist #{card_id}.")
    end
  end
end
