defmodule Yotox.MediaFile do
  def sha256(file_path) do
    initial_hash_state = :crypto.hash_init(:sha256)

    File.stream!(file_path, 2048)
    |> Enum.reduce(initial_hash_state, &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.url_encode64(padding: false)
  end
end
