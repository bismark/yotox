defmodule Mix.Tasks.Yotox.ChapterIcons do
  use Mix.Task

  alias Yotox.{API, Auth, ChapterIcon}

  @shortdoc "Adds numbered pixel icons to an existing MYO playlist"
  @moduledoc """
  Uses explicit Chapter N titles (1–999), leaving other chapters untouched.
  Sets the chapter icon and each of its track icons. Retains other display
  properties and all audio, title, order, cover, and playback data.

      mix yotox.chapter_icons CARD_ID --dry-run
      mix yotox.chapter_icons CARD_ID
      mix yotox.chapter_icons CARD_ID --first-chapter-track 3 --last-chapter-track 47

  Supply both range options to number an inclusive range starting at CHAP 1,
  ignoring titles. Positions are 1-based playlist chapters (one audio file per
  chapter in our importer). Entries outside the range retain their icons.
  Range mode requires one track per selected chapter to avoid ambiguous numbering.

  Dry runs only read the playlist: no icon uploads or playlist writes.
  """

  def run(args) do
    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [dry_run: :boolean, first_chapter_track: :integer, last_chapter_track: :integer]
      )

    unless invalid == [] and match?([_], rest) do
      Mix.raise(
        "Usage: mix yotox.chapter_icons CARD_ID [--first-chapter-track N --last-chapter-track N] [--dry-run]"
      )
    end

    first = opts[:first_chapter_track]
    last = opts[:last_chapter_track]

    unless (is_nil(first) and is_nil(last)) or
             (is_integer(first) and is_integer(last) and first >= 1 and last >= first and
                last - first < 999) do
      Mix.raise(
        "Supply both range options with 1 <= first <= last, selecting at most 999 chapters"
      )
    end

    [card_id] = rest
    {:ok, _} = Application.ensure_all_started(:req)
    auth = Auth.load()
    card = API.get_card(auth, card_id, playable: false).body |> Map.fetch!("card")
    unless card["cardId"] == card_id, do: Mix.raise("Yoto returned a different card ID")
    chapters = card["content"]["chapters"]

    if last && last > length(chapters),
      do:
        Mix.raise("Last chapter track #{last} exceeds the playlist's #{length(chapters)} entries")

    numbers =
      chapters
      |> Enum.with_index(1)
      |> Enum.map(fn {chapter, index} ->
        number =
          cond do
            is_nil(first) ->
              ChapterIcon.number(chapter["title"])

            index < first or index > last ->
              nil

            length(chapter["tracks"]) != 1 ->
              Mix.raise(
                "Entry #{index} has multiple or no tracks; range numbering requires one track per chapter"
              )

            true ->
              index - first + 1
          end

        label = if number, do: "CHAP / #{number}", else: "keep existing icon"
        Mix.shell().info("Entry #{index}: #{inspect(chapter["title"])} → #{label}")
        number
      end)

    count = Enum.count(numbers, & &1)

    cond do
      count == 0 ->
        Mix.shell().info("No numbered chapter titles found; no changes saved.")

      opts[:dry_run] ->
        Mix.shell().info("Preview only; #{count} chapter icons. No uploads or changes saved.")

      true ->
        icons =
          numbers
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq()
          |> Map.new(fn number -> {number, ChapterIcon.upload(auth, number)} end)

        chapters =
          Enum.zip_with(chapters, numbers, fn chapter, number ->
            if number do
              chapter
              |> set_icon(icons[number])
              |> Map.update!("tracks", fn tracks ->
                Enum.map(tracks, &set_icon(&1, icons[number]))
              end)
            else
              chapter
            end
          end)

        payload =
          card
          |> Map.take(~w(cardId title slug content metadata))
          |> put_in(["content", "chapters"], chapters)

        API.update_card(auth, payload)
        Mix.shell().info("Updated #{count} chapter icons on playlist #{card_id}.")
    end
  end

  defp set_icon(item, id) do
    Map.put(item, "display", Map.put(item["display"] || %{}, "icon16x16", "yoto:##{id}"))
  end
end
