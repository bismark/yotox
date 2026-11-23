defmodule Mix.Tasks.Yotox.Retitle do
  use Mix.Task

  alias Yotox.{API, Auth, PlaylistTitles}

  @shortdoc "Cleans chapter and track titles on an existing Yoto MYO playlist"
  @moduledoc """
  Fetches an existing playlist and normalizes its chapter and track titles.
  Retains audio references, artwork, track order, and playback settings.

      mix yotox.retitle CARD_ID --dry-run
      mix yotox.retitle CARD_ID

  Uses credentials saved by mix yotox.login. No audio is uploaded.
  """

  @impl true
  def run(args) do
    {opts, rest, invalid} = OptionParser.parse(args, strict: [dry_run: :boolean])

    unless invalid == [] and match?([_], rest) do
      Mix.raise("Usage: mix yotox.retitle CARD_ID [--dry-run]")
    end

    [card_id] = rest
    {:ok, _} = Application.ensure_all_started(:req)
    auth = Auth.load()
    response = API.get_card(auth, card_id, playable: false)
    card = Map.fetch!(response.body, "card")

    unless card["cardId"] == card_id, do: Mix.raise("Yoto returned a different card ID")

    {payload, changes} = PlaylistTitles.plan(card)

    Enum.each(changes, fn change ->
      Mix.shell().info("#{change.location}: #{inspect(change.before)} → #{inspect(change.after)}")
    end)

    cond do
      changes == [] ->
        Mix.shell().info("Titles already clean; no changes saved.")

      opts[:dry_run] ->
        Mix.shell().info("Preview only; #{length(changes)} title changes. No changes saved.")

      true ->
        API.update_card(auth, payload)
        Mix.shell().info("Updated #{length(changes)} titles on playlist #{card_id}.")
    end
  end
end
