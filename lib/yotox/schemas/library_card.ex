defmodule Yotox.Schemas.LibraryCard do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key false

  @required [:card_id, :slug, :title, :type, :category]
  @optional [:added_at, :author, :description, :cover_printed?]

  schema "library_cards" do
    field :card_id, :string, primary_key: true
    field :slug, :string
    field :title, :string
    field :added_at, :utc_datetime
    field :author, :string
    field :description, :string
    field :type, Ecto.Enum, values: [:playlist, :my_card, :club_collection, :sleep_sound, :radio]
    field :category, Ecto.Enum, values: [:sfx, :radio, :stories, :music, :activities]
    field :cover_printed?, :boolean, source: :cover_printed, default: false
    timestamps()
  end

  def changeset(card \\ %__MODULE__{}, attrs) do
    card
    |> cast(attrs, @required ++ @optional)
    |> validate_required(@required)
  end
end
