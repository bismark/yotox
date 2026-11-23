defmodule Yotox.ChapterIcon do
  @moduledoc "Deterministic 16×16 RGBA chapter icons, rendered with a tiny bitmap font."
  require Logger

  # Keep adjacent chapters distinct and avoid white/pastels on the LED display.
  @palette [
    {48, 192, 176},
    {80, 152, 232},
    {160, 112, 224},
    {224, 104, 176},
    {232, 112, 96},
    {240, 160, 64},
    {216, 192, 64},
    {144, 192, 80},
    {64, 184, 120},
    {64, 176, 208},
    {112, 128, 224},
    {200, 112, 216}
  ]

  @font %{
    "C" => ~w(111 100 100 100 111),
    "H" => ~w(101 101 111 101 101),
    "A" => ~w(010 101 111 101 101),
    "P" => ~w(110 101 110 100 100),
    "0" => ~w(111 101 101 101 111),
    "1" => ~w(010 110 010 010 111),
    "2" => ~w(110 001 010 100 111),
    "3" => ~w(110 001 010 001 110),
    "4" => ~w(101 101 111 001 001),
    "5" => ~w(111 100 110 001 110),
    "6" => ~w(011 100 111 101 111),
    "7" => ~w(111 001 010 010 010),
    "8" => ~w(111 101 111 101 111),
    "9" => ~w(111 101 111 001 110)
  }

  @doc "Extracts an explicit chapter number, never the chapter's playlist position."
  def number(title) when is_binary(title) do
    case Regex.run(~r/^\s*chapter[\s_]+(\d+)(?=$|[\s_: .–—-])/iu, title) do
      [_, digits] ->
        case String.to_integer(digits) do
          n when n in 1..999 -> n
          _ -> nil
        end

      _ ->
        nil
    end
  end

  def number(_), do: nil

  @doc "Validates an optional inclusive range before uploads; returns the range or nil."
  def range!(opts, total \\ nil) do
    first = opts[:first_chapter_track]
    last = opts[:last_chapter_track]

    cond do
      is_nil(first) and is_nil(last) ->
        nil

      not (is_integer(first) and is_integer(last) and first >= 1 and last >= first and
               last - first < 999) ->
        raise ArgumentError,
              "Supply both --first-chapter-track and --last-chapter-track with 1 <= first <= last, selecting at most 999 chapters"

      is_integer(total) and last > total ->
        raise ArgumentError, "Last chapter track #{last} exceeds the #{total} audio files"

      true ->
        first..last
    end
  end

  @doc "Reuses a cached media ID, or uploads and remembers the generated icon."
  def upload(auth, number) do
    image = png(number)
    key = cache_key(auth, image)
    cache = read_cache()

    case key && cache[key] do
      id when is_binary(id) and id != "" ->
        id

      _ ->
        id = upload_image(auth, number, image)
        if key, do: save_cache(key, id)
        id
    end
  end

  defp upload_image(auth, number, image) do
    path =
      Path.join(
        System.tmp_dir!(),
        "yotox-chapter-#{number}-#{System.unique_integer([:positive])}.png"
      )

    try do
      File.write!(path, image)
      id = Yotox.API.upload_icon(auth, path)

      unless is_binary(id) and id != "",
        do: raise("Icon upload returned no mediaId for chapter #{number}")

      id
    after
      File.rm(path)
    end
  end

  # Session identity survives token refreshes but changes when logging into a
  # different account. Do not persist access/refresh tokens or trust unscoped IDs.
  defp cache_key(%{session_id: session, client_id: client}, image)
       when is_binary(session) and session != "" and is_binary(client) do
    :crypto.hash(:sha256, :erlang.term_to_binary({client, session, image}))
    |> Base.encode16(case: :lower)
  end

  defp cache_key(_, _), do: nil

  defp cache_path do
    Application.get_env(:yotox, :yoto_icon_cache_path, ".yoto_icon_cache.json")
  end

  defp read_cache do
    with {:ok, bytes} <- File.read(cache_path()),
         {:ok, %{"version" => 1, "icons" => icons}} when is_map(icons) <- Jason.decode(bytes) do
      icons
    else
      _ -> %{}
    end
  end

  defp save_cache(key, id) do
    path = cache_path()
    tmp = path <> ".tmp-#{System.unique_integer([:positive])}"

    try do
      # Re-read so a previous icon upload in this run isn't overwritten.
      data = Jason.encode!(%{version: 1, icons: Map.put(read_cache(), key, id)})

      with :ok <- File.write(tmp, data), :ok <- File.rename(tmp, path) do
        :ok
      else
        {:error, reason} ->
          Logger.warning("Could not save chapter icon cache: #{inspect(reason)}")
      end
    after
      File.rm(tmp)
    end
  end

  @doc "Builds a PNG with CHAP above a number (1–999), cycling through a 12-color palette."
  def png(number) when is_integer(number) and number in 1..999 do
    digits = Integer.to_string(number)
    scale = if number < 100, do: 2, else: 1
    {r, g, b} = Enum.at(@palette, rem(number - 1, length(@palette)))
    label_color = {div(r * 3, 4), div(g * 3, 4), div(b * 3, 4), 255}

    pixels =
      %{}
      |> draw("CHAP", 0, 1, label_color)
      |> draw(digits, if(scale == 2, do: 6, else: 8), scale, {r, g, b, 255})

    # PNG scanlines use filter 0; color type 6 is non-indexed RGBA.
    data =
      for y <- 0..15, into: <<>> do
        row =
          for x <- 0..15, into: <<>> do
            {r, g, b, a} = Map.get(pixels, {x, y}, {0, 0, 0, 0})
            <<r, g, b, a>>
          end

        <<0, row::binary>>
      end

    <<137, 80, 78, 71, 13, 10, 26, 10>> <>
      chunk("IHDR", <<16::32, 16::32, 8, 6, 0, 0, 0>>) <>
      chunk("IDAT", :zlib.compress(data)) <> chunk("IEND", <<>>)
  end

  def png(_), do: raise(ArgumentError, "chapter number must be an integer from 1 to 999")

  defp draw(pixels, text, top, scale, color) do
    left = div(16 - (String.length(text) * 4 - 1) * scale, 2)

    text
    |> String.graphemes()
    |> Enum.with_index()
    |> Enum.reduce(pixels, fn {char, index}, pixels ->
      for {row, y} <- Enum.with_index(Map.fetch!(@font, char)),
          {bit, x} <- Enum.with_index(String.graphemes(row)),
          bit == "1",
          dx <- 0..(scale - 1),
          dy <- 0..(scale - 1),
          reduce: pixels do
        acc -> Map.put(acc, {left + (index * 4 + x) * scale + dx, top + y * scale + dy}, color)
      end
    end)
  end

  defp chunk(type, data) do
    <<byte_size(data)::32, type::binary, data::binary, :erlang.crc32(type <> data)::32>>
  end
end
