defmodule Yotox.LibroFM.YotoImporter do
  @moduledoc """
  Imports Libro.fm audiobooks into Yoto custom playlists.

  Supported source modes:
  - `isbn`: resolves an owned audiobook ISBN before importing
  - `isbns`: combines owned audiobooks in the supplied order into one playlist
  - `source_dir`: imports from a local directory that already contains audio files
  """

  require Logger

  alias Yotox.API
  alias Yotox.ChapterIcon
  alias Yotox.LibroFM.Api, as: LibroApi
  alias Yotox.Track
  alias Yotox.VttParser

  @audio_exts MapSet.new(~w(.aac .flac .m4a .m4b .mp3 .ogg .opus .wav))
  @download_exts MapSet.union(@audio_exts, MapSet.new(~w(.vtt .zip)))
  @image_exts MapSet.new(~w(.jpeg .jpg .png .webp))
  @download_key_tokens ~w(audio chapter content download file media part track)
  @image_key_tokens ~w(art artwork avatar cover image thumbnail)

  @type import_result :: %{
          card_id: String.t() | nil,
          source_dir: String.t(),
          title: String.t(),
          track_count: non_neg_integer(),
          working_dir: String.t()
        }

  @spec import(keyword()) :: import_result()
  def import(opts) do
    opts = normalize_opts(opts)
    ChapterIcon.range!(opts)

    unless is_integer(opts[:upload_concurrency]) and opts[:upload_concurrency] in 1..8 do
      raise ArgumentError, "--upload-concurrency must be an integer from 1 to 8"
    end

    if opts[:add_to_library?] do
      raise "--add-to-library is unavailable in the official Yoto API. " <>
              "Create the MYO playlist, then manage your family library in the Yoto app."
    end

    source = source_from_opts!(opts)

    if match?({:isbns, _}, source) and opts[:vtt_path] do
      raise ArgumentError,
            "--vtt-path applies to one book. Combined imports use each book's downloaded VTT."
    end

    opts =
      case source do
        {:source_dir, _} -> opts
        _ -> Keyword.put(opts, :libro_auth, load_or_login_libro_auth(opts))
      end

    source = resolve_isbn_source(source, opts)
    working_dir = build_working_dir(opts, source)

    File.mkdir_p!(working_dir)

    yoto_auth = load_or_login_yoto_auth(opts)

    {title, source_dir, inferred_cover_path, audio_files, track_prefixes} =
      case source do
        {:audiobooks, books} ->
          prepare_from_audiobooks(books, opts, working_dir)

        source ->
          {title, source_dir, cover} =
            case source do
              {:audiobook, book} -> prepare_from_audiobook(book, opts, working_dir)
              {:source_dir, source_dir} -> prepare_from_source_dir(source_dir, opts)
            end

          {title, source_dir, cover, prepare_audio_files(source_dir, working_dir, opts), %{}}
      end

    opts = Keyword.put(opts, :track_prefixes, track_prefixes)

    cover_path =
      opts[:cover_image]
      |> fallback_to(inferred_cover_path)
      |> fallback_to(find_cover_file(source_dir))
      |> ensure_cover_path!(working_dir)

    if audio_files == [] do
      raise "No supported audio files found in #{source_dir}"
    end

    IO.puts("Using #{length(audio_files)} audio file(s)")
    ChapterIcon.range!(opts, length(audio_files))

    cover_ref =
      run_step("upload cover #{inspect(Path.basename(cover_path))}", fn ->
        upload_cover_and_get_ref!(yoto_auth, cover_path)
      end)

    tracks = upload_tracks(yoto_auth, audio_files, opts)

    playlist_res =
      run_step("create playlist #{inspect(title)}", fn ->
        API.create_playlist(yoto_auth, title, cover_ref, tracks,
          show_overlay?: opts[:show_overlay?]
        )
      end)

    card_id = extract_card_id(playlist_res.body)

    %{
      card_id: card_id,
      title: title,
      track_count: length(tracks),
      source_dir: source_dir,
      working_dir: working_dir
    }
  end

  @doc false
  def normalize_url("//" <> rest), do: "https://" <> rest
  def normalize_url(url) when is_binary(url), do: url
  def normalize_url(_), do: nil

  @doc false
  def extract_download_urls(payload) do
    payload
    |> collect_urls()
    |> Enum.filter(&download_candidate?/1)
    |> Enum.map(&normalize_url(&1.url))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  @doc false
  def extract_cover_url(payload) do
    with nil <- find_first_string_by_key(payload, "cover_url"),
         nil <- find_first_string_by_key(payload, "coverUrl") do
      payload
      |> collect_urls()
      |> Enum.filter(&cover_candidate?/1)
      |> Enum.sort_by(&cover_candidate_priority/1)
      |> Enum.map(&normalize_url(&1.url))
      |> List.first()
    else
      url -> normalize_url(url)
    end
  end

  defp normalize_opts(opts) do
    Keyword.merge(
      [
        add_to_library?: false,
        show_overlay?: false,
        split_m4b?: true,
        upload_poll_interval_ms: 2_000,
        upload_timeout_ms: 180_000,
        upload_concurrency: 3,
        working_dir: "downloads/libro_to_yoto"
      ],
      opts
    )
  end

  defp source_from_opts!(opts) do
    sources = Enum.filter([:isbn, :isbns, :source_dir], &present?(opts[&1]))

    case sources do
      [:isbn] ->
        {:isbn, LibroApi.normalize_isbn!(opts[:isbn])}

      [:isbns] ->
        unless is_list(opts[:isbns]) and length(opts[:isbns]) >= 2 do
          raise ArgumentError, "isbns must be a list of at least two audiobook ISBNs"
        end

        {:isbns, Enum.map(opts[:isbns], &LibroApi.normalize_isbn!/1)}

      [key] ->
        {key, opts[key]}

      _ ->
        raise "Provide exactly one source: --isbn, --isbns, or --source-dir"
    end
  end

  @doc "Looks up a Libro.fm audiobook ID without downloading or uploading anything."
  def lookup_audiobook_id(isbn, opts \\ []) do
    isbn = LibroApi.normalize_isbn!(isbn)
    book = LibroApi.audiobook_by_isbn(load_or_login_libro_auth(opts), isbn)
    book["id"]
  end

  defp resolve_isbn_source({:isbn, isbn}, opts) do
    book = LibroApi.audiobook_by_isbn(opts[:libro_auth], isbn)
    IO.puts("ISBN #{isbn} -> Libro audiobook #{book["id"]}")
    {:audiobook, book}
  end

  defp resolve_isbn_source({:isbns, isbns}, opts) do
    books = LibroApi.audiobooks_by_isbn(opts[:libro_auth], isbns)
    Enum.each(books, &IO.puts("ISBN #{&1["isbn"]} -> Libro audiobook #{&1["id"]}"))
    {:audiobooks, books}
  end

  defp resolve_isbn_source(source, _opts), do: source

  defp prepare_audio_files(source_dir, working_dir, opts) do
    extract_zip_archives(source_dir)

    source_dir
    |> discover_audio_files()
    |> maybe_split_single_m4b(source_dir, working_dir, opts)
  end

  defp prepare_from_audiobooks(audiobooks, opts, working_dir) do
    book_opts = Keyword.delete(opts, :title)

    books =
      audiobooks
      |> Enum.with_index(1)
      |> Enum.map(fn {book, index} ->
        isbn = book["isbn"]
        book_dir = Path.join(working_dir, "book-#{index}-#{isbn}")
        File.mkdir_p!(book_dir)
        IO.puts("Preparing book #{index}/#{length(audiobooks)} (ISBN #{isbn})")
        {title, source_dir, cover} = prepare_from_audiobook(book, book_opts, book_dir)
        files = prepare_audio_files(source_dir, book_dir, book_opts)

        if files == [], do: raise("No supported audio files found for ISBN #{isbn}")
        %{title: title, cover: cover, files: files}
      end)

    title = opts[:title] || Enum.map_join(books, " + ", & &1.title)
    files = Enum.flat_map(books, & &1.files)
    prefixes = Map.new(for book <- books, path <- book.files, do: {path, book.title})
    {title, working_dir, hd(books).cover, files, prefixes}
  end

  defp prepare_from_audiobook(book, opts, working_dir) do
    libro_auth = opts[:libro_auth] || load_or_login_libro_auth(opts)
    download_info = LibroApi.download_info(libro_auth, book["isbn"])

    File.write!(Path.join(working_dir, "audiobook.json"), Jason.encode!(book, pretty: true))

    title = opts[:title] || book["title"] || "Libro Audiobook #{book["id"]}"
    source_dir = Path.join(working_dir, "source")
    File.mkdir_p!(source_dir)

    download_urls =
      download_info
      |> extract_download_urls()
      |> choose_download_urls()

    if download_urls == [] do
      raise """
      Could not find downloadable audio URLs for ISBN #{book["isbn"]}.
      Try local mode with --source-dir after downloading the audiobook from Libro.fm.
      """
    end

    download_urls
    |> Enum.with_index(1)
    |> Enum.each(fn {url, idx} -> download_asset!(url, idx, source_dir) end)

    cover_path =
      case opts[:cover_image] do
        nil ->
          book
          |> extract_cover_url()
          |> maybe_download_cover(source_dir)

        explicit ->
          explicit
      end

    {title, source_dir, cover_path}
  end

  defp prepare_from_source_dir(source_dir, opts) do
    unless File.dir?(source_dir) do
      raise "Source directory does not exist: #{source_dir}"
    end

    title = opts[:title] || infer_title_from_dir(source_dir)
    {title, source_dir, opts[:cover_image]}
  end

  defp choose_download_urls(urls) do
    has_zip? = Enum.any?(urls, &zip_url?/1)

    if has_zip? do
      Enum.filter(urls, &(zip_url?(&1) or vtt_url?(&1)))
    else
      urls
    end
  end

  defp zip_url?(url), do: extension_for_url(url) == ".zip"
  defp vtt_url?(url), do: extension_for_url(url) == ".vtt"

  defp maybe_download_cover(nil, _source_dir), do: nil

  defp maybe_download_cover(cover_url, source_dir) do
    ext = extension_for_url(cover_url)
    ext = if ext in @image_exts, do: ext, else: ".jpg"
    path = unique_path(Path.join(source_dir, "cover#{ext}"))
    IO.puts("Downloading cover art")
    res = Req.get!(cover_url, into: File.stream!(path))

    if res.status >= 400 do
      raise "Cover download failed with status #{res.status}"
    end

    path
  end

  defp download_asset!(url, index, source_dir) do
    filename =
      url
      |> guessed_filename(index)
      |> sanitize_filename()

    path = unique_path(Path.join(source_dir, filename))

    IO.puts("Downloading asset #{index}: #{url}")
    res = Req.get!(url, into: File.stream!(path))

    if res.status >= 400 do
      raise "Asset download failed with status #{res.status} for #{url}"
    end

    path
    |> maybe_rename_from_content_disposition(res)
    |> maybe_add_extension_from_content_type(res)
  end

  defp guessed_filename(url, index) do
    url = normalize_url(url)
    uri = URI.parse(url || "")
    basename = uri.path |> to_string() |> Path.basename()

    cond do
      basename in ["", "."] -> "asset_#{index}"
      true -> basename
    end
  end

  defp maybe_rename_from_content_disposition(path, res) do
    case header_value(res, "content-disposition") do
      nil ->
        path

      disposition ->
        case parse_content_disposition_filename(disposition) do
          nil ->
            path

          filename ->
            renamed_path =
              Path.join(Path.dirname(path), sanitize_filename(filename))
              |> unique_path()

            File.rename!(path, renamed_path)
            renamed_path
        end
    end
  end

  defp parse_content_disposition_filename(disposition) do
    cond do
      match = Regex.run(~r/filename\*=UTF-8''([^;]+)/i, disposition) ->
        [_, encoded] = match
        URI.decode(encoded)

      match = Regex.run(~r/filename=\"?([^\";]+)\"?/i, disposition) ->
        [_, plain] = match
        plain

      true ->
        nil
    end
  end

  defp maybe_add_extension_from_content_type(path, res) do
    if Path.extname(path) != "" do
      path
    else
      content_type = header_value(res, "content-type")

      ext =
        cond do
          is_nil(content_type) -> nil
          String.contains?(content_type, "audio/mpeg") -> ".mp3"
          String.contains?(content_type, "audio/mp4") -> ".m4a"
          String.contains?(content_type, "audio/x-m4b") -> ".m4b"
          String.contains?(content_type, "application/zip") -> ".zip"
          String.contains?(content_type, "text/vtt") -> ".vtt"
          true -> nil
        end

      case ext do
        nil ->
          path

        ext ->
          renamed = unique_path(path <> ext)
          File.rename!(path, renamed)
          renamed
      end
    end
  end

  defp extract_zip_archives(source_dir) do
    source_dir
    |> Path.join("**/*.zip")
    |> Path.wildcard()
    |> Enum.each(fn zip_path ->
      extract_dir =
        zip_path
        |> Path.basename()
        |> Path.rootname()
        |> then(&Path.join(Path.dirname(zip_path), &1))

      unless File.dir?(extract_dir) do
        IO.puts("Extracting #{Path.basename(zip_path)}")
        File.mkdir_p!(extract_dir)

        case :zip.extract(String.to_charlist(zip_path), cwd: String.to_charlist(extract_dir)) do
          {:ok, _files} -> :ok
          {:error, reason} -> raise "Failed to extract #{zip_path}: #{inspect(reason)}"
        end
      end
    end)
  end

  defp discover_audio_files(source_dir) do
    source_dir
    |> Path.join("**/*")
    |> Path.wildcard()
    |> Enum.filter(&File.regular?/1)
    |> Enum.filter(
      &(Path.extname(&1)
        |> String.downcase()
        |> then(fn ext -> MapSet.member?(@audio_exts, ext) end))
    )
    |> Enum.sort_by(&{track_number(&1), natural_sort_key(&1), &1})
  end

  defp track_number(path) do
    with true <- executable_available?("ffprobe"),
         {output, 0} <-
           System.cmd("ffprobe", [
             "-v",
             "quiet",
             "-i",
             path,
             "-show_entries",
             "format_tags=track",
             "-of",
             "default=noprint_wrappers=1:nokey=1"
           ]),
         trimmed when trimmed != "" <- String.trim(output),
         {num, _} <- trimmed |> String.split("/") |> hd() |> Integer.parse() do
      num
    else
      _ -> :infinity
    end
  end

  defp natural_sort_key(path) do
    path
    |> Path.basename()
    |> Path.rootname()
    |> String.downcase()
    |> then(&Regex.scan(~r/\d+|[^\d]+/, &1))
    |> List.flatten()
    |> Enum.map(fn piece ->
      case Integer.parse(piece) do
        {num, ""} -> {:num, num}
        _ -> {:text, piece}
      end
    end)
  end

  defp maybe_split_single_m4b(audio_files, source_dir, working_dir, opts) do
    split_m4b? = opts[:split_m4b?]

    case {split_m4b?, audio_files} do
      {true, [path]} ->
        case Path.extname(path) |> String.downcase() do
          ".m4b" ->
            maybe_split_m4b(path, source_dir, working_dir, opts)

          _ ->
            audio_files
        end

      _ ->
        audio_files
    end
  end

  defp maybe_split_m4b(m4b_path, source_dir, working_dir, opts) do
    case resolve_vtt_path(opts, source_dir) do
      nil ->
        [m4b_path]

      vtt_path ->
        ensure_executable!("ffmpeg", "M4B chapter splitting requires ffmpeg")
        ensure_executable!("ffprobe", "M4B chapter splitting requires ffprobe")

        chapters =
          vtt_path
          |> VttParser.extract_chapters()
          |> Enum.with_index(1)
          |> Enum.map(fn {chapter, idx} ->
            chapter_number = chapter.chapter_number || idx
            seconds = VttParser.timestamp_to_ms(chapter.timestamp) / 1000
            {chapter_number, seconds}
          end)
          |> Enum.sort_by(&elem(&1, 1))

        if length(chapters) < 2 do
          [m4b_path]
        else
          split_dir = Path.join(working_dir, "split_chapters")

          IO.puts(
            "Splitting M4B into #{length(chapters)} chapters using #{Path.basename(vtt_path)}"
          )

          VttParser.split_m4b(m4b_path, chapters, split_dir)

          discover_audio_files(split_dir)
        end
    end
  end

  defp resolve_vtt_path(opts, source_dir) do
    case opts[:vtt_path] do
      nil ->
        source_dir
        |> Path.join("**/*.vtt")
        |> Path.wildcard()
        |> Enum.sort()
        |> List.first()

      explicit ->
        explicit
    end
  end

  defp upload_tracks(yoto_auth, audio_files, opts) do
    total = length(audio_files)
    icon_range = ChapterIcon.range!(opts, total)

    # Prepare icons serially so shared image IDs/cache writes aren't duplicated
    # by concurrent audio workers. The numbered inputs retain source order.
    prepared =
      audio_files
      |> Enum.with_index(1)
      |> Enum.map(fn {path, idx} ->
        title = track_title(path, idx)

        icon_number =
          cond do
            icon_range && idx in icon_range -> idx - icon_range.first + 1
            icon_range -> nil
            opts[:chapter_icons?] -> ChapterIcon.number(title)
            true -> nil
          end

        icon_id =
          if icon_number do
            run_step("upload chapter #{icon_number} icon", fn ->
              ChapterIcon.upload(yoto_auth, icon_number)
            end)
          end

        title =
          case Map.get(opts[:track_prefixes], path) do
            nil -> title
            book_title -> "#{book_title}: #{title}"
          end

        {path, idx, title, icon_id}
      end)

    IO.puts("Uploading with concurrency #{opts[:upload_concurrency]}")

    prepared
    |> Task.async_stream(
      fn {path, idx, title, icon_id} ->
        try do
          IO.puts("Uploading track #{idx}/#{total}: #{Path.basename(path)}")

          track =
            run_step("upload track #{idx}/#{total} #{inspect(Path.basename(path))}", fn ->
              upload_id =
                retry_on_transport_error(fn -> API.start_upload_file(yoto_auth, path) end)

              upload =
                wait_for_upload!(
                  yoto_auth,
                  upload_id,
                  opts[:upload_poll_interval_ms],
                  opts[:upload_timeout_ms]
                )

              %Track{
                channels: upload.channels,
                format: upload.format,
                duration: upload.duration,
                file_size: upload.file_size,
                title: title,
                icon_id: icon_id,
                track_id: upload.track_id
              }
            end)

          {:ok, track}
        rescue
          error -> {:error, error, __STACKTRACE__}
        end
      end,
      max_concurrency: opts[:upload_concurrency],
      ordered: true,
      timeout: :infinity
    )
    |> Enum.map(fn
      {:ok, {:ok, track}} -> track
      {:ok, {:error, error, stacktrace}} -> reraise error, stacktrace
      {:exit, reason} -> raise "Audio upload worker exited: #{inspect(reason)}"
    end)
  end

  defp wait_for_upload!(auth_info, upload_id, poll_interval_ms, timeout_ms) do
    started_at = System.monotonic_time(:millisecond)
    do_wait_for_upload(auth_info, upload_id, poll_interval_ms, timeout_ms, started_at)
  end

  defp do_wait_for_upload(auth_info, upload_id, poll_interval_ms, timeout_ms, started_at) do
    case API.check_upload(auth_info, upload_id) do
      {:ok, upload} ->
        upload

      :processing ->
        now = System.monotonic_time(:millisecond)

        if now - started_at > timeout_ms do
          raise "Timed out waiting for upload #{upload_id}"
        end

        Process.sleep(poll_interval_ms)
        do_wait_for_upload(auth_info, upload_id, poll_interval_ms, timeout_ms, started_at)

      :error ->
        raise "Yoto upload #{upload_id} failed"
    end
  end

  defp track_title(path, idx) do
    with true <- executable_available?("ffprobe"),
         {output, 0} <-
           System.cmd("ffprobe", [
             "-v",
             "quiet",
             "-i",
             path,
             "-show_entries",
             "format_tags=title",
             "-of",
             "default=noprint_wrappers=1:nokey=1"
           ]),
         title when is_binary(title) <- String.trim(output),
         true <- title != "" do
      normalize_track_title(title)
    else
      _ ->
        path
        |> Path.basename()
        |> Path.rootname()
        |> String.replace(~r/^\d+[\s_]+/, "")
        |> normalize_track_title()
        |> fallback_to("Track #{idx}")
    end
  end

  @doc "Cleans separators and chapter labels while preserving the title's wording and casing."
  def normalize_track_title(title) do
    title
    |> String.trim()
    |> String.split(~r/_+/, trim: true)
    |> Enum.map(&capitalize_initial/1)
    |> Enum.join(" ")
    |> String.replace(~r/\s+/u, " ")
    |> String.replace(~r/^chapter\s+(\d+)\s*[:.\-–—]?\s+(.+)$/iu, "Chapter \\1: \\2")
  end

  defp capitalize_initial(text) do
    case text |> String.trim() |> String.next_grapheme() do
      nil -> ""
      {first, rest} -> String.upcase(first) <> rest
    end
  end

  defp upload_cover_and_get_ref!(yoto_auth, cover_path) do
    cover_res = API.upload_image(yoto_auth, cover_path)

    case extract_uploaded_cover_ref(cover_res.body) do
      nil ->
        raise "Cover upload succeeded but response did not contain a coverImage mediaUrl or mediaId"

      cover_ref ->
        cover_ref
    end
  end

  defp extract_uploaded_cover_ref(body) when is_map(body) do
    # Prefer the stable public URL over signed URLs which expire
    get_in(body, ["coverImage", "mediaUrl"]) ||
      with(
        media_id when is_binary(media_id) <- get_in(body, ["coverImage", "mediaId"]),
        do: "yoto:##{media_id}"
      )
  end

  defp extract_uploaded_cover_ref(_), do: nil

  defp run_step(step, fun) do
    fun.()
  rescue
    error ->
      Logger.error("Yoto import failed during #{step} (#{inspect(error.__struct__)})")
      reraise error, __STACKTRACE__
  end

  defp ensure_cover_path!(nil, _working_dir) do
    raise "No cover image found. Use --cover-image or provide cover art in the source."
  end

  defp ensure_cover_path!(path, working_dir) do
    unless File.regular?(path) do
      raise "Cover image file does not exist: #{path}"
    end

    if (Path.extname(path) |> String.downcase()) in [".jpg", ".jpeg"] do
      path
    else
      ensure_executable!("ffmpeg", "Converting non-JPEG cover images requires ffmpeg")

      target = Path.join(working_dir, "cover.jpg")

      {_, status} =
        System.cmd("ffmpeg", ["-y", "-hide_banner", "-loglevel", "error", "-i", path, target],
          stderr_to_stdout: true
        )

      if status != 0 do
        raise "Failed to convert cover image to JPEG: #{path}"
      end

      target
    end
  end

  defp find_cover_file(source_dir) do
    source_dir
    |> Path.join("**/*")
    |> Path.wildcard()
    |> Enum.filter(&File.regular?/1)
    |> Enum.filter(
      &(Path.extname(&1)
        |> String.downcase()
        |> then(fn ext -> MapSet.member?(@image_exts, ext) end))
    )
    |> Enum.sort_by(fn path ->
      basename = path |> Path.basename() |> String.downcase()
      priority = if String.contains?(basename, "cover"), do: 0, else: 1
      {priority, natural_sort_key(path)}
    end)
    |> List.first()
  end

  defp extract_card_id(body) when is_map(body) do
    get_in(body, ["card", "cardId"]) || body["cardId"] || body["id"]
  end

  defp extract_card_id(_), do: nil

  defp load_or_login_yoto_auth(opts) do
    if opts[:yoto_username] || opts[:yoto_password] do
      raise "Yoto password login is no longer supported. Set YOTO_CLIENT_ID and run mix yotox.login."
    end

    Yotox.load_auth_info()
  end

  defp load_or_login_libro_auth(opts) do
    libro_username = opts[:libro_username] || System.get_env("LIBRO_FM_USERNAME")
    libro_password = opts[:libro_password] || System.get_env("LIBRO_FM_PASSWORD")

    cond do
      present?(libro_username) and present?(libro_password) ->
        auth = LibroApi.login(libro_username, libro_password)
        Yotox.save_libro_auth_info(auth)
        auth

      File.exists?(".libro_auth_info") ->
        Yotox.load_libro_auth_info() |> normalize_libro_auth()

      true ->
        raise "Missing Libro.fm credentials. Set LIBRO_FM_USERNAME/LIBRO_FM_PASSWORD or provide .libro_auth_info"
    end
  end

  defp normalize_libro_auth(%{access_token: _} = auth), do: auth

  defp normalize_libro_auth(auth) when is_map(auth) do
    %{
      access_token: auth["access_token"] || auth[:access_token],
      created_at: auth["created_at"] || auth[:created_at]
    }
  end

  defp build_working_dir(opts, source) do
    base = opts[:working_dir]
    timestamp = DateTime.utc_now() |> Calendar.strftime("%Y%m%d-%H%M%S")

    source_part =
      case source do
        {:audiobook, book} -> "isbn-#{book["isbn"]}"
        {:audiobooks, _books} -> "combined-books"
        {:source_dir, source_dir} -> "local-#{Path.basename(source_dir)}"
      end

    slug = source_part |> to_string() |> sanitize_filename() |> Path.rootname()
    Path.join(base, "#{timestamp}-#{slug}")
  end

  defp infer_title_from_dir(source_dir) do
    source_dir
    |> Path.basename()
    |> String.replace(~r/[_-]+/, " ")
    |> String.trim()
  end

  defp sanitize_filename(name) do
    name
    |> to_string()
    |> String.replace(~r/[^\w.\- ]+/u, "_")
    |> String.replace(~r/\s+/, "_")
    |> String.trim("_")
    |> case do
      "" -> "file"
      sanitized -> sanitized
    end
  end

  defp unique_path(path) do
    if File.exists?(path) do
      ext = Path.extname(path)
      base = path |> Path.basename(ext)
      dir = Path.dirname(path)

      Stream.iterate(1, &(&1 + 1))
      |> Enum.find_value(fn n ->
        candidate = Path.join(dir, "#{base}-#{n}#{ext}")
        if File.exists?(candidate), do: nil, else: candidate
      end)
    else
      path
    end
  end

  defp collect_urls(term, path \\ [])

  defp collect_urls(term, path) when is_map(term) do
    Enum.flat_map(term, fn {key, value} ->
      collect_urls(value, path ++ [key_to_string(key)])
    end)
  end

  defp collect_urls(term, path) when is_list(term) do
    term
    |> Enum.with_index()
    |> Enum.flat_map(fn {value, idx} ->
      collect_urls(value, path ++ [Integer.to_string(idx)])
    end)
  end

  defp collect_urls(term, path) when is_binary(term) do
    [%{path: path, url: term}]
  end

  defp collect_urls(_term, _path), do: []

  defp download_candidate?(%{path: path, url: url}) do
    url = normalize_url(url)

    cond do
      not is_binary(url) ->
        false

      not String.starts_with?(url, ["https://", "http://"]) ->
        false

      true ->
        ext = extension_for_url(url)
        image_context? = Enum.any?(path, &contains_token?(&1, @image_key_tokens))
        download_context? = Enum.any?(path, &contains_token?(&1, @download_key_tokens))

        cond do
          ext in @image_exts -> false
          ext in @download_exts -> true
          image_context? -> false
          download_context? -> true
          true -> false
        end
    end
  end

  defp cover_candidate?(%{path: path, url: url}) do
    url = normalize_url(url)

    if is_binary(url) and String.starts_with?(url, ["https://", "http://"]) do
      ext = extension_for_url(url)
      path_is_image? = Enum.any?(path, &contains_token?(&1, @image_key_tokens))

      ext in @image_exts or path_is_image? or String.contains?(url, "covers.libro.fm")
    else
      false
    end
  end

  defp cover_candidate_priority(%{path: path, url: url}) do
    path_key = Enum.join(path, ".") |> String.downcase()

    cond do
      String.contains?(path_key, "cover_url") -> 0
      String.contains?(url, "covers.libro.fm") -> 1
      true -> 2
    end
  end

  defp find_first_string_by_key(term, target_key)

  defp find_first_string_by_key(term, target_key) when is_map(term) do
    direct =
      Enum.find_value(term, fn {key, value} ->
        if key_to_string(key) == target_key and is_binary(value) and String.trim(value) != "" do
          value
        end
      end)

    direct ||
      Enum.find_value(term, fn {_key, value} -> find_first_string_by_key(value, target_key) end)
  end

  defp find_first_string_by_key(term, target_key) when is_list(term) do
    Enum.find_value(term, &find_first_string_by_key(&1, target_key))
  end

  defp find_first_string_by_key(_, _), do: nil

  defp extension_for_url(url) do
    url
    |> normalize_url()
    |> then(&URI.parse(&1 || ""))
    |> Map.get(:path, "")
    |> Path.extname()
    |> String.downcase()
  end

  defp contains_token?(value, tokens) do
    value = value |> to_string() |> String.downcase()
    Enum.any?(tokens, &String.contains?(value, &1))
  end

  defp header_value(%Req.Response{headers: headers}, key) do
    target = String.downcase(key)

    Enum.find_value(headers, fn {header_key, header_val} ->
      if String.downcase(header_key) == target do
        header_val |> List.wrap() |> List.first()
      end
    end)
  end

  defp key_to_string(key) when is_atom(key), do: Atom.to_string(key)
  defp key_to_string(key) when is_binary(key), do: key
  defp key_to_string(key), do: to_string(key)

  defp ensure_executable!(name, reason) do
    unless executable_available?(name) do
      raise reason
    end
  end

  defp executable_available?(name), do: System.find_executable(name) != nil

  defp present?(value), do: value not in [nil, ""]

  defp fallback_to(primary, _fallback) when primary not in [nil, ""], do: primary
  defp fallback_to(_primary, fallback), do: fallback

  defp retry_on_transport_error(fun, retries \\ 3) do
    fun.()
  rescue
    e in Req.TransportError ->
      if retries > 0 do
        Logger.warning(
          "Yoto upload transport error; retrying in 3s (#{retries} retries left, reason=#{inspect(e.reason)})"
        )

        Process.sleep(3_000)
        retry_on_transport_error(fun, retries - 1)
      else
        reraise e, __STACKTRACE__
      end
  end
end
