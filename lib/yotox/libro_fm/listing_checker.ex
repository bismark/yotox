defmodule Yotox.LibroFM.ListingChecker do
  @moduledoc """
  Utility to dump all ISBNs from Libro.fm sale listings.
  """

  alias Yotox.LibroFM.Api

  # Children's audiobooks
  @genre_id 3

  def dump_all_isbns(opts \\ []) do
    genre_id = Keyword.get(opts, :genre_id, @genre_id)
    fetch_all_pages(genre_id, 1, [])
  end

  defp fetch_all_pages(genre_id, page, acc) do
    IO.puts("Fetching page #{page}...")

    response = Api.fetch_genre_page(genre_id, page: page, on_sale: true)
    %{"audiobook_collection" => collection} = response
    %{"audiobooks" => audiobooks, "page" => current, "total_pages" => total} = collection

    isbns = Enum.map(audiobooks, & &1["isbn"])
    new_acc = acc ++ isbns

    IO.puts("  Page #{current}/#{total}: #{length(isbns)} books")

    if current < total do
      # Small delay to be nice to the API
      Process.sleep(500)
      fetch_all_pages(genre_id, page + 1, new_acc)
    else
      IO.puts("\nTotal: #{length(new_acc)} ISBNs from listings")
      new_acc
    end
  end
end
