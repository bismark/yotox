defmodule Mix.Tasks.Yotox.LibroBookId do
  use Mix.Task

  @shortdoc "Looks up a Libro.fm audiobook ID by audiobook ISBN without importing"
  @moduledoc """
      mix yotox.libro_book_id <isbn>

  Uses the saved Libro.fm login or LIBRO_FM_USERNAME/LIBRO_FM_PASSWORD.
  Does not require a Yoto login or upload anything.
  """

  @impl Mix.Task
  def run([isbn]) do
    Yotox.LibroFM.Api.normalize_isbn!(isbn)
    Application.ensure_all_started(:req)
    id = Yotox.LibroFM.YotoImporter.lookup_audiobook_id(isbn)
    Mix.shell().info(to_string(id))
  end

  def run(_args), do: Mix.raise("Usage: mix yotox.libro_book_id <isbn>")
end
