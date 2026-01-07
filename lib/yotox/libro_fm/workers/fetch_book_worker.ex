defmodule Yotox.LibroFM.Workers.FetchBookWorker do
  @moduledoc """
  Oban worker that fetches details for a single audiobook.
  """

  use Oban.Worker, queue: :libro, max_attempts: 3

  alias Yotox.LibroFM.BookFetcher

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"isbn" => isbn}}) do
    isbn = if is_binary(isbn), do: String.to_integer(isbn), else: isbn
    IO.puts("[FetchBookWorker] Fetching #{isbn}...")

    case BookFetcher.fetch_and_store(isbn) do
      :ok ->
        IO.puts("[FetchBookWorker] #{isbn} -> Done")
        :ok

      {:error, reason} ->
        IO.puts("[FetchBookWorker] #{isbn} -> #{reason}")
        :ok
    end
  end
end
