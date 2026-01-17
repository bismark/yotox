defmodule Yotox.LibroFM.Workers.FetchBookWorker do
  @moduledoc """
  Oban worker that fetches details for a single audiobook.
  """

  use Oban.Worker, queue: :libro, max_attempts: 3

  alias Yotox.LibroFM.BookFetcher

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"isbn" => isbn}}) do
    isbn = if is_binary(isbn), do: String.to_integer(isbn), else: isbn

    case BookFetcher.fetch_and_store(isbn) do
      {:ok, :new} ->
        IO.puts("[FetchBookWorker] #{isbn} -> NEW")
        :ok

      {:ok, :price_changed} ->
        IO.puts("[FetchBookWorker] #{isbn} -> PRICE CHANGED")
        :ok

      {:ok, :price_same} ->
        IO.puts("[FetchBookWorker] #{isbn} -> price same")
        :ok

      {:ok, :no_price} ->
        IO.puts("[FetchBookWorker] #{isbn} -> no price data")
        :ok

      {:error, reason} ->
        IO.puts("[FetchBookWorker] #{isbn} -> #{reason}")
        :ok
    end
  end
end
