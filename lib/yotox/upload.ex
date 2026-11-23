defmodule Yotox.Upload do
  @derive Jason.Encoder

  @type t :: %__MODULE__{
          duration: integer(),
          channels: :stereo | :mono,
          format: String.t(),
          file_size: integer(),
          track_id: String.t()
        }

  defstruct [
    :duration,
    :channels,
    :format,
    :file_size,
    :track_id
  ]
end
