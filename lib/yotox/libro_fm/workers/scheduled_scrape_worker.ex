defmodule Yotox.LibroFM.Workers.ScheduledScrapeWorker do
  @moduledoc """
  Cron-scheduled worker that triggers the daily Libro.fm scrape.
  """

  use Oban.Worker, queue: :libro, max_attempts: 1

  alias Yotox.LibroFM.Scraper

  @impl Oban.Worker
  def perform(_job) do
    IO.puts("[ScheduledScrapeWorker] Starting daily scrape...")
    Scraper.start_scrape()
    :ok
  end
end
