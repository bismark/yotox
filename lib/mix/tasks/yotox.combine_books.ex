defmodule Mix.Tasks.Yotox.CombineBooks do
  use Mix.Task

  @shortdoc "Combines owned Libro.fm audiobooks into one Yoto playlist in ISBN order"
  @moduledoc """
  Downloads owned Libro.fm audiobooks and combines their tracks into one playlist.
  Books follow the supplied ISBN order; each book's tracks keep their normal order.
  Track titles include the book title. Cover art defaults to the first book's cover.

      mix yotox.combine_books 9781234567890 9781234567891 --title "My Collection"

  Accepts the same options as `mix yotox.libro_to_yoto`, including `--cover-image`,
  `--chapter-icons`, and `--upload-concurrency`. Alternatively, pass ISBNs as a
  comma-separated list with `--isbns`.
  Combined imports discover VTT files per book and do not accept `--vtt-path`.
  """

  @impl Mix.Task
  def run(args), do: Mix.Tasks.Yotox.LibroToYoto.run(args, :combine)
end
