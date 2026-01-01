defmodule Yotox.Upload do
  @derive Jason.Encoder

  @type t :: %__MODULE__{
          duration: integer(),
          channels: :stereo | :mono,
          file_size: integer(),
          track_id: String.t()
        }

  defstruct [
    :duration,
    :channels,
    :file_size,
    :track_id
  ]
end

