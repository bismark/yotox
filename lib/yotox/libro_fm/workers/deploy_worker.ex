defmodule Yotox.LibroFM.Workers.DeployWorker do
  @moduledoc """
  Deploys the audiobooks HTML to Cloudflare Pages after scraping completes.
  """

  use Oban.Worker, queue: :libro, max_attempts: 3

  alias Yotox.LibroFM.Cloudflare

  @impl Oban.Worker
  def perform(_job) do
    IO.puts("[DeployWorker] Deploying to Cloudflare...")

    case Cloudflare.deploy() do
      {:ok, deployment_id} ->
        IO.puts("[DeployWorker] Deployment successful: #{deployment_id}")
        :ok

      {:error, reason} ->
        IO.puts("[DeployWorker] Deployment failed: #{inspect(reason)}")
        {:error, reason}
    end
  end
end
