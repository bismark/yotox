defmodule Yotox do
  import Ecto.Query
  alias Yotox.API
  alias Yotox.Schemas.LibraryCard
  alias Yotox.LibraryRepo

  def multi_track_cards() do
    metadata_paths = Path.wildcard("dumps/official/*/metadata.json") |> Enum.sort()
    Enum.filter(metadata_paths, fn path ->
      %{"chapters" => chapters} = Jason.decode!(File.read!(path))
      Enum.any?(chapters, fn %{"tracks" => tracks} ->
        length(tracks) > 1
      end)
    end)
    #|> Enum.map(& &1["card_id"])
  end

  def import_dumped_library() do
    metadata_paths = Path.wildcard("dumps/official/*/metadata.json") |> Enum.sort()

    Enum.map(metadata_paths, fn path ->
      metadata = Jason.decode!(File.read!(path))

      [_, _, dirname, _] = Path.split(path)
      [_, slug] = String.split(dirname, "-", parts: 2)

      %{
        "description" => description,
        "title" => title,
        "card_id" => card_id,
      } = metadata

      %{
        card_id: card_id,
        slug: slug,
        title: title,
        description: description,
        type: :my_card,
        category: "stories"
      }
      |> LibraryCard.changeset()
      |> LibraryRepo.insert(on_conflict: :nothing)
    end)
  end

  def write_library_sql(auth_info, opts) do
    %{"cards" => cards} = API.get_library(auth_info).body
    do_write_library_sql(cards, opts)
  end

  def do_write_library_sql(cards, opts) do
    target_share_type = Keyword.get(opts, :share_type, "yoto")

    cards
    |> Enum.filter(fn %{"shareType" => share_type} -> share_type == target_share_type end)
    |> Enum.reject(fn %{"reason" => reason} -> reason == "instant-access-add" end)
    |> Enum.map(fn card ->
    %{
      "addedAt" => added_at,
      "card" => %{
        "cardId" => card_id,
        "title" => title,
        "metadata" => metadata,
      } = card_data,
      "reason" => reason
    } = card

    slug = card_data["slug"]
    author = 
        with "" <- metadata["author"], do: nil
    description = 
      with "" <- metadata["description"], do: nil
    availability = card_data["availability"]
    category = metadata["category"]

    type =
      case {reason, availability, category} do
        {"user-add", nil, _} -> :club_collection
        {"user-add", "free", _} -> :my_card
        {"free-content-add", "free", "sfx"} -> :sleep_sound
        {"free-content-add", "free", "radio"} -> :radio
        {"free-content-add", "free", "stories"} -> :my_card
        {"free-content-add", "free", "activities"} -> :my_card
        {reason, _, _} when reason in ["app-scan-add", "qs-param-add", "physical-add"] -> :my_card
      end

    %{
      card_id: card_id,
      slug: slug,
      added_at: added_at,
      category: category,
      title: title,
      author: author,
      type: type,
      description: description
    }
    |> LibraryCard.changeset()
    |> LibraryRepo.insert(on_conflict: :nothing)
    end)
  end

  def write_library(auth_info) do
    %{"cards" => cards} = API.get_library(auth_info).body
    do_write_library(cards)
  end

  def do_write_library(cards) do
    cards
    |> Enum.filter(fn %{"shareType" => share_type} -> share_type == "yoto" end)
    |> Enum.map(fn card ->
    %{
      "addedAt" => added_at,
      "card" => %{
        "cardId" => card_id,
        "title" => title,
        "metadata" => %{
            "category" => category,
        } = metadata,
      } = card_data,
      "reason" => reason
    } = card

    slug = card_data["slug"]
    author = metadata["author"]
    availability = card_data["availability"]

    %{
      availability: availability,
      added_at: added_at,
      card_id: card_id,
      slug: slug,
      category: category,
      title: title,
      author: author,
      reason: reason
    }
    end)
    |> then(fn cards ->
      File.open!("library.csv", [:write, :utf8], fn file ->
        cards |> CSV.encode(headers: true) |> Enum.each(&IO.write(file, &1))
      end)
    end)
  end

  def load_libro_auth_info() do
    File.read!(".libro_auth_info") |> Jason.decode!(keys: :atoms)
  end

  def save_libro_auth_info(auth_info) do
    File.write!(".libro_auth_info", Jason.encode!(auth_info))
  end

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

  def dump_url_data(url, filename) do
    %{"props" => %{"pageProps" => page_props}} =
      Req.get!(url).body
      |> Floki.parse_document!()
      |> Floki.find("script[id=\"__NEXT_DATA__\"]")
      |> Floki.text(js: true)
      |> Jason.decode!()

    page_props |> Jason.encode!(pretty: true) |> then(&File.write!(filename, &1))
  end

  def dump_card_from_url(url, opts \\ []) do
    %{"props" => %{"pageProps" => page_props}} =
      Req.get!(url).body
      |> Floki.parse_document!()
      |> Floki.find("script[id=\"__NEXT_DATA__\"]")
      |> Floki.text(js: true)
      |> Jason.decode!()

    do_dump_card(page_props, opts)
  end

  def dump_library(auth_info, opts \\ []) do
    base_path = "dumps/official"

    dumped_cards =
      File.ls!(base_path)
      |> Enum.filter(&(Path.join(base_path, &1) |> File.dir?()))
      |> Enum.map(&(String.split(&1, "-", parts: 2) |> hd()))
      |> MapSet.new()

    %{"cards" => cards} = API.get_library(auth_info).body

    target_share_type = Keyword.get(opts, :share_type, "yoto")

    cards
    |> Enum.filter(fn %{"shareType" => share_type} -> share_type == target_share_type end)
    |> Enum.reject(fn %{"card" => %{"metadata" => metadata}} ->
      metadata["category"] == "radio"
    end)
    # |> Enum.reject(fn %{"card" => %{"metadata" => %{"category" => category}}} ->
    #   category == "sfx"
    # end)
    |> Enum.each(fn %{"cardId" => card_id} = _card ->
      unless MapSet.member?(dumped_cards, card_id) do
        json = API.get_card(auth_info, card_id).body
        do_dump_card(json, opts)
      end
    end)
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
        "title" => title,
        "metadata" => %{"cover" => %{"imageL" => cover_image}} = metadata,
        "content" => %{"chapters" => chapters}
      } = card
    } = json

    slug = with "" <- card["slug"], do: nil

    {chapters, downloads} =
      chapters
      |> Enum.map_reduce([], fn chapter, downloads ->
        %{
          "display" => chatper_display,
          "title" => title,
          "key" => chapter_key,
          "tracks" => tracks
        } = chapter

        chapter_icon = chatper_display["icon16x16"]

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
                path =
                  if multiple_tracks? do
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

        downloads = 
          if chapter_icon do
            [{"#{chapter_key}.png", chapter_icon} | downloads]
          else
            downloads
          end

        {%{duration: chapter["duration"], title: title, key: chapter_key, tracks: tracks},
         downloads}
      end)

    downloads = [{"cover.jpg", cover_image} | downloads]

    slug = Keyword.get(opts, :slug, slug)
    extra_path = Keyword.get(opts, :extra_path, "official")

    dir_name = [card_id, slug] |> Enum.reject(&is_nil/1) |> Enum.join("-")

    base_path = Path.join(["dumps", extra_path, dir_name])

    File.mkdir_p!(base_path)

    Task.async_stream(
      downloads,
      fn {filename, url} ->
        path = Path.join(base_path, filename)
        Req.get!(url, into: File.stream!(path))
      end,
      timeout: 30_000
    )
    |> Stream.run()

    File.write!(
      Path.join(base_path, "metadata.json"),
      Jason.encode!(
        %{
          title: title,
          description: metadata["description"],
          chapters: chapters,
          card_id: card_id
        },
        pretty: true
      )
    )
  end

  def dump_club_card_availability(auth_info) do
    res = API.get_club_library(auth_info)
    %{"cards" => cards} = res.body

    stores =
      Enum.flat_map(cards, fn %{"clubAvailability" => stores} ->
        Enum.map(stores, fn %{"store" => store} -> store end)
      end)
      |> Enum.uniq()
      |> Enum.sort()

    res =
      do_dump_club_card_availability(cards, stores)
      |> Enum.sort_by(fn [_, title | _] -> title end)

    res = [["cardId", "title"] ++ stores | res]

    File.open!("club_cards.csv", [:write, :utf8], fn file ->
      res |> CSV.encode() |> Enum.each(&IO.write(file, &1))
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

  def find_missing_cards() do
    cards = LibraryRepo.all(LibraryCard)

    paths = Enum.map(cards, fn card ->
      Path.join(["dumps/official", "#{card.card_id}-#{card.slug}"])
    end)

    Enum.filter(paths, fn path -> !File.dir?(path) end)
  end

  def generate_library_covers_html(opts) do
    cards = LibraryRepo.all(
      from l in LibraryCard,
        #where: l.cover_printed? == false,
      where: l.type == :club_collection,
      order_by: [desc: l.added_at, asc: l.title],
      limit: 36
    )

    card_ids = Enum.map(cards, & &1.card_id)

    generate_covers_html(card_ids, opts)

    Enum.each(cards, fn card ->
      LibraryRepo.update!(LibraryCard.changeset(card, %{cover_printed?: true}))
    end)
  end

  def generate_covers_html(card_ids, opts) do
    type = Keyword.get(opts, :type, :original)

    {template_file, output_file, pdf_file} =
      case type do
        :full -> {"priv/covers-full.html.eex", "covers-full.html", "covers-full.pdf"}
        :original -> {"priv/covers.html.eex", "covers.html", "covers.pdf"}
      end

    path_prefix = Keyword.get(opts, :path_prefix, "official")

    image_paths =
      Path.wildcard("dumps/#{path_prefix}/*/cover.jpg")
      |> Enum.filter(fn path ->
        [_, _, dir_name, _] = Path.split(path)
        card_id = String.split(dir_name, "-", parts: 2) |> hd()
        Enum.member?(card_ids, card_id)
      end)
      |> Enum.sort()

    template = EEx.eval_file(
      template_file,
      assigns: [image_paths: image_paths]
    )

    File.write!(output_file, template)

    System.cmd("/Applications/Chromium.app/Contents/MacOS/Chromium", ["--headless","--disable-gpu","--print-to-pdf=#{pdf_file}","--no-margins","--print-to-pdf-no-header","--page-size=Letter",output_file])
  end
end
