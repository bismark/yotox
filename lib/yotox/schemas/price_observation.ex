defmodule Yotox.Schemas.PriceObservation do
  use Ecto.Schema
  import Ecto.Changeset

  alias Yotox.Schemas.Audiobook

  @required [:isbn, :observed_at]
  @optional [:sale_price, :retail_price, :on_sale]

  schema "price_observations" do
    field :isbn, :integer
    field :sale_price, :decimal
    field :retail_price, :decimal
    field :on_sale, :boolean, default: false
    field :observed_at, :utc_datetime

    belongs_to :audiobook, Audiobook, foreign_key: :isbn, references: :isbn, define_field: false
  end

  def changeset(observation \\ %__MODULE__{}, attrs) do
    observation
    |> cast(attrs, @required ++ @optional)
    |> validate_required(@required)
  end
end
