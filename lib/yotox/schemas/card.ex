defmodule Yotox.Schemas.Card do
  use Ecto.Schema

  @primary_key false

  schema "cards" do
    field :card_id, :string, primary_key: true
    field :title, :string
    field :au, :utc_datetime
    field :ca, :utc_datetime
    field :eu, :utc_datetime
    field :uk, :utc_datetime
    field :us, :utc_datetime
  end
end
