# Prints response structure only. Scalar values (including URLs/tokens) are redacted.
defmodule LibroResponseShape do
  def shape(_value, 0), do: "…"

  def shape(value, depth) when is_map(value) do
    Map.new(value, fn {key, item} -> {key, shape(item, depth - 1)} end)
  end

  def shape(value, depth) when is_list(value) do
    %{
      "count" => length(value),
      "sample_shapes" => value |> Enum.take(2) |> Enum.map(&shape(&1, depth - 1))
    }
  end

  def shape(value, depth) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, decoded} when is_map(decoded) or is_list(decoded) ->
        %{"json_string" => shape(decoded, depth - 1)}

      _ ->
        "<string>"
    end
  end

  def shape(nil, _depth), do: "<null>"
  def shape(value, _depth) when is_boolean(value), do: "<boolean>"
  def shape(value, _depth) when is_number(value), do: "<number>"
end

isbn = List.first(System.argv()) || "9781666658330"
Yotox.LibroFM.Api.normalize_isbn!(isbn)
{:ok, _} = Application.ensure_all_started(:req)
auth = Yotox.load_libro_auth_info()

for {label, fetch} <- [
      {"library", fn -> Yotox.LibroFM.Api.get_library(auth) end},
      {"library book by ISBN", fn -> Yotox.LibroFM.Api.audiobook_by_isbn(auth, isbn) end},
      {"packaged M4B", fn -> Yotox.LibroFM.Api.packaged_m4b_info(auth, isbn) end},
      {"MP3 manifest", fn -> Yotox.LibroFM.Api.download_manifest(auth, isbn) end}
    ] do
  IO.puts("\n#{label} response shape:")

  try do
    fetch.()
    |> LibroResponseShape.shape(6)
    |> Jason.encode!(pretty: true)
    |> IO.puts()
  rescue
    error -> IO.puts("Request failed (#{inspect(error.__struct__)}); no response values printed.")
  end
end
