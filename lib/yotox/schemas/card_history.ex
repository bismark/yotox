defmodule Yotox.Schemas.CardHistory do
  use Ecto.Schema

  @primary_key false

  schema "card_histories" do
    field :card_id, :string
    field :title, :string
    field :action, Ecto.Enum, values: [:add, :remove, :update]
    field :au, :utc_datetime
    field :ca, :utc_datetime
    field :eu, :utc_datetime
    field :uk, :utc_datetime
    field :us, :utc_datetime
    timestamps(updated_at: false)
  end
end
