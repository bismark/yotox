defmodule Yotox.Scriptures do
  alias Yotox.API

  @base_dir :yotox |> :code.priv_dir() |> to_string()

  @api_url "https://www.churchofjesuschrist.org/study/api/v3/language-pages/type/content?lang=eng&uri="

  def fix_metadata(:bom) do
    files = File.ls!("downloads/") |> Enum.filter(&(Path.extname(&1) == ".mp3"))

    files
    |> Enum.each(fn file ->
      file_path = Path.join("downloads", file)
      temp_path = Path.join("downloads", "tmp.mp3")
      IO.inspect(file_path)

      {output, 0} =
        System.cmd("ffprobe", [
          "-v",
          "quiet",
          "-i",
          file_path,
          "-show_entries",
          "format_tags=title",
          "-of",
          "default=noprint_wrappers=1:nokey=1"
        ])

      title = output |> String.trim_trailing(" (male voice)\n")

      System.cmd("ffmpeg", [
        "-y",
        "-hide_banner",
        "-loglevel",
        "fatal",
        "-i",
        file_path,
        "-map",
        "0:a",
        "-metadata",
        "title=#{title}",
        "-c",
        "copy",
        temp_path
      ])

      File.rename!(temp_path, file_path)
    end)

    :ok
  end

  def download_mp3s(:bom) do
    list =
      Path.join(@base_dir, "scriptures-bom.json")
      |> File.read!()
      |> Jason.decode!()
      |> Enum.filter(fn
        "/scriptures/bofm/1-ne/" <> _ -> true
        _ -> false
      end)

    list
    |> Task.async_stream(fn chapter_slug ->
      Process.sleep(1000)
      res = Req.get!(@api_url <> chapter_slug)
      %{"meta" => %{"audio" => audio_variansts}} = res.body

      %{"mediaUrl" => media_url} =
        Enum.find(audio_variansts, fn %{"variant" => variant} -> variant == "male" end)

      {chapter_slug, media_url}
    end)
    |> Task.async_stream(fn {:ok, {chapter_slug, media_url}} ->
      "/scriptures/bofm/" <> chapter_slug = chapter_slug
      [book, chapter] = String.split(chapter_slug, "/")
      filename = "downloads/#{book}-#{chapter}.mp3"
      Req.get!(media_url, into: File.stream!(filename))
    end)
    |> Stream.run()
  end

  def upload_icons(auth_info, :bom) do
    icon_dir = Path.join(@base_dir, "bofm-icons")

    icons =
      File.ls!(icon_dir)
      |> Enum.filter(&(Path.extname(&1) == ".png"))

    icons
    |> Map.new(fn icon ->
      icon_path = Path.join(icon_dir, icon)

      icon_id = API.upload_icon(auth_info, icon_path)
      {Path.rootname(icon), icon_id}
    end)
    |> Jason.encode!(pretty: true)
    |> then(&File.write!(Path.join(@base_dir, "bofm-icons.json"), &1))
  end

  def upload_chapters(auth_info, :bom) do
    files = File.ls!("downloads/") |> Enum.filter(&(Path.extname(&1) == ".mp3"))

    files
    |> Task.async_stream(
      fn file ->
        Process.sleep(1000)
        IO.puts("Uploading #{file}")
        file_path = Path.join("downloads", file)
        upload_id = API.start_upload_file(auth_info, file_path)
        IO.puts("Uploaded #{file} as #{upload_id}")
        {Path.rootname(file), upload_id}
      end,
      timeout: 30_000,
      max_concurrency: 2
    )
    |> Task.async_stream(
      fn {:ok, {chapter_slug, upload_id}} ->
        upload = do_check_upload(auth_info, upload_id)
        {chapter_slug, upload}
      end,
      timeout: 20_000
    )
    |> Enum.into([])
    |> Enum.unzip()
    |> elem(1)
    |> Map.new()
  end

  defp do_check_upload(auth_info, upload_id) do
    IO.puts("Checking #{upload_id}")

    case API.check_upload(auth_info, upload_id) do
      :processing ->
        Process.sleep(2000)
        do_check_upload(auth_info, upload_id)

      {:ok, upload} ->
        upload
    end
  end

  def load_chapters(:bom) do
    upload_info = File.read!(Path.join(@base_dir, "bom-upload.json")) |> Jason.decode!()
    icon_info = File.read!(Path.join(@base_dir, "bofm-icons.json")) |> Jason.decode!()

    list = Path.join(@base_dir, "scriptures-bom.json") |> File.read!() |> Jason.decode!()

    Enum.map(list, fn "/scriptures/bofm/" <> slug ->
      [book, chapter] = String.split(slug, "/")
      chapter_slug = "#{book}-#{chapter}"

      %{
        "duration" => duration,
        "channels" => channels,
        "file_size" => file_size,
        "track_id" => track_id
      } = Map.fetch!(upload_info, chapter_slug)

      icon_id = Map.fetch!(icon_info, chapter_slug)
      file_path = Path.join("downloads", "#{chapter_slug}.mp3")

      {title, 0} =
        System.cmd("ffprobe", [
          "-v",
          "quiet",
          "-i",
          file_path,
          "-show_entries",
          "format_tags=title",
          "-of",
          "default=noprint_wrappers=1:nokey=1"
        ])

      %Yotox.Track{
        duration: duration,
        title: String.trim(title),
        icon_id: icon_id,
        channels: channels,
        file_size: file_size,
        track_id: track_id
      }
    end)
  end
end
