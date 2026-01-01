defmodule Yotox do
  alias Yotox.API

  def load_auth_info() do
    auth_info =
      File.read!(".auth_info")
      |> Jason.decode!(keys: :atoms)
      |> Map.update!(:expires, &(&1 |> DateTime.from_iso8601() |> elem(1)))

    if DateTime.compare(auth_info.expires, DateTime.utc_now()) == :lt do
      auth_info = API.refresh_token(auth_info)
      save_auth_info(auth_info)
      auth_info
    else
      auth_info
    end
  end

  def save_auth_info(auth_info) do
    File.write!(".auth_info", Jason.encode!(auth_info))
  end

  def dump_card_from_url(url, opts \\ []) do
    %{"props" => %{"pageProps" => page_props}} = Req.get!(url).body |> Floki.parse_document!() |> Floki.find("script[id=\"__NEXT_DATA__\"]") |> Floki.text(js: true) |> Jason.decode!()
    do_dump_card(page_props, opts)
  end

  def dump_card(auth_info, card_id, opts \\ []) do
    res = API.get_card(auth_info, card_id)
    json = res.body

    do_dump_card(json, opts)
  end

  defp do_dump_card(json, opts) do
    %{
      "card" => %{
        "cardId" => card_id,
        "slug" => slug,
        "title" => title,
        "metadata" => %{"description" => description, "cover" => %{"imageL" => cover_image}},
        "content" => %{ "chapters" => chapters}
      }
    } = json

    {chapters, downloads} =
      chapters
      |> Enum.map_reduce([], fn chapter, downloads ->
        %{
          "display" => %{"icon16x16" => chapter_icon},
          "title" => title,
          "key" => chapter_key,
          "tracks" => tracks
        } = chapter

        multiple_tracks? = length(tracks) > 1

        {tracks, downloads} =
          Enum.map_reduce(tracks, downloads, fn track, downloads ->
            %{
              "duration" => duration,
              "title" => title,
              "key" => track_key,
              "trackUrl" => track_url
            } = track

            downloads =
              case track do
                %{"display" => %{"icon16x16" => icon}} when icon != chapter_icon ->
                  [{"#{chapter_key}_#{track_key}.png", icon} | downloads]

                _ ->
                  downloads
              end

            downloads =
            if Keyword.get(opts, :full_backup?, false) do
              path = if multiple_tracks? do
                "#{chapter_key}_#{track_key}.m4a"
              else
                "#{chapter_key}.m4a"
              end

              [{path, track_url} | downloads]
            else
              downloads
            end

            {%{duration: duration, title: title, key: track_key}, downloads}
          end)

        downloads = [{"#{chapter_key}.png", chapter_icon} | downloads]

        {%{duration: chapter["duration"], title: title, key: chapter_key, tracks: tracks}, downloads}
      end)

    downloads = [{"cover.jpg", cover_image} | downloads]

    slug = Keyword.get(opts, :slug, slug)
    extra_path = Keyword.get(opts, :extra_path, "")

    base_path = Path.join(["dumps", extra_path, slug])

    File.mkdir_p!(base_path)

    Task.async_stream(downloads, fn {filename, url} ->
      path = Path.join(base_path, filename)
      Req.get!(url, into: File.stream!(path))
    end, timeout: 30_000)
    |> Stream.run()

    File.write!(
      Path.join(base_path, "metadata.json"),
      Jason.encode!(%{
        title: title,
        description: description,
        chapters: chapters,
        card_id: card_id
      }, pretty: true)
    )
  end

  def dump_club_card_availability(auth_info) do
    res = API.get_club_library(auth_info)
    %{"cards" => cards} = res.body
    stores = Enum.flat_map(cards, fn %{"clubAvailability" => stores} -> 
      Enum.map(stores, fn %{"store" => store} -> store end)
    end)
    |> Enum.uniq()
    |> Enum.sort()

    res =
      do_dump_club_card_availability(cards, stores)
      |> Enum.sort_by(fn [_, title | _] -> title end)

    res = [["cardId", "title"] ++ stores | res]

    File.open!("club_cards.csv", [:write, :utf8], fn file ->
      res |> CSV.encode |> Enum.each(&IO.write(file, &1))
    end)
  end

  def do_dump_club_card_availability(cards, all_stores) do
    cards
    |> Enum.map(fn card ->
      %{"cardId" => card_id, "title" => title, "clubAvailability" => card_stores} = card

      store_availability =
        Enum.map(all_stores, fn store ->
          Enum.find_value(card_stores, false, fn
            %{"store" => ^store, "from" => date} -> date
            %{"store" => ^store} -> true
            _ -> false
          end)
        end)
      [card_id, title] ++ store_availability
    end)
  end
end
