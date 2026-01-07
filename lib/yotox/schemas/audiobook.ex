defmodule Yotox.Schemas.Audiobook do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key false

  @required [:isbn, :title]
  @optional [
    :subtitle,
    :author,
    :language,
    :series_name,
    :series_num,
    :description,
    :link,
    :duration_seconds,
    :last_fetched_at,
    :ignored,
    :ignore_reason,
    # Price fields
    :sale_price,
    :retail_price,
    :on_sale,
    :price_updated_at,
    :lowest_price,
    :lowest_price_at,
    :last_sale_price,
    :last_sale_at
  ]

  schema "audiobooks" do
    field :isbn, :integer, primary_key: true
    field :title, :string
    field :subtitle, :string
    field :author, :string
    field :language, :string
    field :series_name, :string
    field :series_num, :string
    field :description, :string
    field :link, :string
    field :duration_seconds, :integer
    field :last_fetched_at, :utc_datetime
    field :ignored, :boolean, default: false
    field :ignore_reason, :string

    # Current price
    field :sale_price, :decimal
    field :retail_price, :decimal
    field :on_sale, :boolean, default: false
    field :price_updated_at, :utc_datetime

    # Lowest ever
    field :lowest_price, :decimal
    field :lowest_price_at, :utc_datetime

    # Last sale (when currently off-sale)
    field :last_sale_price, :decimal
    field :last_sale_at, :utc_datetime

    timestamps()
  end

  def changeset(audiobook \\ %__MODULE__{}, attrs) do
    audiobook
    |> cast(attrs, @required ++ @optional)
    |> validate_required(@required)
  end
end
