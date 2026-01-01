defmodule Yotox.Track do
  @type t :: %__MODULE__{
          duration: integer(),
          title: String.t(),
          channels: :stereo | :mono,
          file_size: integer(),
          icon_id: String.t(),
          track_id: String.t()
        }

  defstruct [
    :duration,
    :title,
    :channels,
    :file_size,
    :icon_id,
    :track_id
  ]
end
