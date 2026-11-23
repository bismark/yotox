defmodule Mix.Tasks.Yotox.Login do
  use Mix.Task

  @shortdoc "Sign in to Yoto using the official browser OAuth flow"
  @moduledoc """
  Set :yoto_client_id in config/config.exs to a public client registered at
  https://dashboard.yoto.dev/. YOTO_CLIENT_ID overrides it at runtime.
  Register http://127.0.0.1:54387/callback as a redirect URL, then run:

      mix yotox.login

  Use --redirect-uri http://127.0.0.1:PORT/callback for a different registered port.
  """

  @impl true
  def run(args) do
    {opts, rest, invalid} = OptionParser.parse(args, strict: [redirect_uri: :string])
    if invalid != [] or rest != [], do: Mix.raise("Usage: mix yotox.login [--redirect-uri URL]")
    {:ok, _} = Application.ensure_all_started(:bandit)
    {:ok, _} = Application.ensure_all_started(:req)
    Yotox.Auth.login(opts)
    Mix.shell().info("Yoto login saved. You can now run the importer.")
  end
end
