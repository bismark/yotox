defmodule Yotox.PlaylistTitles do
  @moduledoc "Prepares title-only updates to existing MYO playlists."

  alias Yotox.LibroFM.YotoImporter

  @doc "Returns the editable playlist payload and a list of chapter/track title changes."
  def plan(%{"cardId" => card_id, "content" => %{"chapters" => chapters}} = card)
      when is_binary(card_id) and card_id != "" and is_list(chapters) do
    {chapters, changes} =
      chapters
      |> Enum.with_index(1)
      |> Enum.map_reduce([], fn {chapter, chapter_index}, changes ->
        {chapter, change} = normalize(chapter, "Chapter #{chapter_index}")

        {tracks, track_changes} =
          chapter
          |> Map.fetch!("tracks")
          |> Enum.with_index(1)
          |> Enum.map_reduce([], fn {track, track_index}, acc ->
            {track, change} = normalize(track, "Chapter #{chapter_index}, track #{track_index}")
            {track, acc ++ change}
          end)

        {Map.put(chapter, "tracks", tracks), changes ++ change ++ track_changes}
      end)

    # Exclude server-owned response fields, while retaining the editable content,
    # metadata, and stable media references exactly as returned by the API.
    payload =
      card
      |> Map.take(~w(cardId title slug content metadata))
      |> put_in(["content", "chapters"], chapters)

    {payload, changes}
  end

  defp normalize(%{"title" => title} = item, location) when is_binary(title) do
    cleaned = YotoImporter.normalize_track_title(title)

    if cleaned == title or cleaned == "" do
      {item, []}
    else
      {Map.put(item, "title", cleaned), [%{location: location, before: title, after: cleaned}]}
    end
  end
end
