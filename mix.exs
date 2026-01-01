defmodule Yotox.MixProject do
  use Mix.Project

  def project do
    [
      app: :yotox,
      version: "0.1.0",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:uniq, "~> 0.6.1"},
      {:req, "~> 0.5.6"},
      {:csv, "~> 3.2"},
      {:floki, "~> 0.36.2"}
    ]
  end
end
