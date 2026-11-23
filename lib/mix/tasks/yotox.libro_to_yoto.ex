defmodule Mix.Tasks.Yotox.LibroToYoto do
  use Mix.Task

  alias Yotox.LibroFM.YotoImporter

  @shortdoc "Imports a Libro.fm audiobook into a Yoto custom playlist"

  @switches [
    add_to_library: :boolean,
    cover_image: :string,
    chapter_icons: :boolean,
    first_chapter_track: :integer,
    last_chapter_track: :integer,
    libro_password: :string,
    libro_username: :string,
    isbn: :string,
    isbns: :string,
    show_overlay: :boolean,
    source_dir: :string,
    split_m4b: :boolean,
    title: :string,
    upload_concurrency: :integer,
    upload_poll_interval_ms: :integer,
    upload_timeout_ms: :integer,
    vtt_path: :string,
    working_dir: :string,
    yoto_password: :string,
    yoto_username: :string
  ]

  @aliases [
    c: :cover_image,
    s: :source_dir,
    t: :title
  ]

  @impl Mix.Task
  def run(args), do: run(args, :import)

  @doc false
  def run(args, mode) do
    {opts, argv, invalid} = OptionParser.parse(args, strict: @switches, aliases: @aliases)

    if invalid != [] do
      invalid_flags =
        invalid
        |> Enum.map(fn {name, _value} -> "--#{name}" end)
        |> Enum.join(", ")

      Mix.raise("Unknown option(s): #{invalid_flags}\n\n#{usage()}")
    end

    opts =
      case {mode, argv} do
        {:combine, [_ | _]} ->
          if opts[:isbns], do: Mix.raise("Use positional ISBNs or --isbns, not both")
          Keyword.put(opts, :isbns, Enum.join(argv, ","))

        {_, []} ->
          opts

        _ ->
          Mix.raise("Unexpected arguments: #{Enum.join(argv, " ")}\n\n#{usage()}")
      end

    if mode == :combine and not present?(opts[:isbns]) do
      Mix.raise("Usage: mix yotox.combine_books <isbn1> <isbn2> [more ISBNs] [options]")
    end

    opts = normalize_opts(opts)
    validate_source_opts!(opts)

    Mix.Task.run("app.start")

    result = YotoImporter.import(build_importer_opts(opts))

    card_suffix =
      case result.card_id do
        nil -> ""
        card_id -> " (card #{card_id})"
      end

    Mix.shell().info(
      "Created playlist '#{result.title}' with #{result.track_count} tracks#{card_suffix}"
    )

    Mix.shell().info("Working directory: #{result.working_dir}")
    Mix.shell().info("Source directory: #{result.source_dir}")
  end

  defp normalize_opts(opts) do
    Keyword.merge(
      [
        add_to_library: false,
        show_overlay: false,
        split_m4b: true,
        upload_poll_interval_ms: 2_000,
        upload_timeout_ms: 180_000,
        working_dir: "downloads/libro_to_yoto"
      ],
      opts
    )
  end

  defp validate_source_opts!(opts) do
    sources = Enum.filter([:isbn, :isbns, :source_dir], &present?(opts[&1]))

    unless length(sources) == 1 do
      Mix.raise("Provide exactly one source: --isbn, --isbns, or --source-dir\n\n#{usage()}")
    end

    if opts[:isbn], do: Yotox.LibroFM.Api.normalize_isbn!(opts[:isbn])

    if opts[:isbns] do
      opts[:isbns] |> parse_isbns() |> Enum.each(&Yotox.LibroFM.Api.normalize_isbn!/1)
    end
  end

  defp parse_isbns(value) do
    case String.split(value, ",", trim: false) |> Enum.map(&String.trim/1) do
      isbns when length(isbns) >= 2 -> isbns
      _ -> Mix.raise("--isbns requires at least two comma-separated audiobook ISBNs")
    end
  end

  defp build_importer_opts(opts) do
    [
      add_to_library?: opts[:add_to_library],
      cover_image: opts[:cover_image],
      chapter_icons?: opts[:chapter_icons],
      first_chapter_track: opts[:first_chapter_track],
      last_chapter_track: opts[:last_chapter_track],
      libro_password: opts[:libro_password],
      libro_username: opts[:libro_username],
      isbn: opts[:isbn],
      isbns: if(opts[:isbns], do: parse_isbns(opts[:isbns])),
      show_overlay?: opts[:show_overlay],
      source_dir: opts[:source_dir],
      split_m4b?: opts[:split_m4b],
      title: opts[:title],
      upload_concurrency: opts[:upload_concurrency] || 3,
      upload_poll_interval_ms: opts[:upload_poll_interval_ms],
      upload_timeout_ms: opts[:upload_timeout_ms],
      vtt_path: opts[:vtt_path],
      working_dir: opts[:working_dir],
      yoto_password: opts[:yoto_password],
      yoto_username: opts[:yoto_username]
    ]
  end

  defp present?(value), do: value not in [nil, ""]

  defp usage do
    """
    Usage:
      mix yotox.libro_to_yoto --isbn <isbn> [options]
      mix yotox.libro_to_yoto --isbns <isbn1,isbn2,...> [options]
      mix yotox.libro_to_yoto --source-dir <dir> [options]

    Source options (exactly one required):
      --isbn <isbn>                Look up an owned audiobook and import it
      --isbns <isbn1,isbn2,...>     Combine owned books in this order into one playlist
      --source-dir <dir>           Local directory containing audio files

    Common options:
      --title <title>              Playlist title override
      --cover-image <path>         Local cover art file override
      --show-overlay               Show chapter numbers on Yoto card
      --chapter-icons              Add colored CHAP / N icons using Chapter N titles
      --first-chapter-track <n>     Start numbered icons at this audio file (1-based)
      --last-chapter-track <n>      End numbered icons here (inclusive; both required)
      --add-to-library             Unsupported by the official API (fails before upload)
      --working-dir <dir>          Working directory (default: downloads/libro_to_yoto)

    Audio preparation options:
      Icon range options enable icons automatically, numbering the selected files
      from CHAP 1. Other files keep default icons. Positions use final sorted files,
      after any M4B splitting. Without icon options, all icons remain default.

      --split-m4b                  Split single M4B using VTT chapters (default: true)
      --vtt-path <path>            Explicit VTT file path for chapter splitting

    Upload options:
      --upload-concurrency <n>       Tracks uploaded/transcoded concurrently (default: 3; 1–8)
      --upload-poll-interval-ms <ms>  Poll interval for transcode status
      --upload-timeout-ms <ms>         Max wait per track upload

    Yoto authentication:
      Set YOTO_CLIENT_ID and run mix yotox.login before importing.

    Libro auth options (optional if .libro_auth_info already exists):
      --libro-username <email>
      --libro-password <password>

    Environment variable alternatives:
      LIBRO_FM_USERNAME, LIBRO_FM_PASSWORD
    """
  end
end
