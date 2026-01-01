defmodule Yotox.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      Yotox.ClubRepo
    ]

    opts = [strategy: :one_for_one, name: Yotox.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
