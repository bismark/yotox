defmodule Yotox.Schemas.Audiobook do
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias Yotox.LibroRepo
  alias Yotox.Schemas.PriceObservation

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
    :ignore_reason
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

    has_many :price_observations, PriceObservation, foreign_key: :isbn, references: :isbn

    timestamps()
  end

  def changeset(audiobook \\ %__MODULE__{}, attrs) do
    audiobook
    |> cast(attrs, @required ++ @optional)
    |> validate_required(@required)
  end

  @doc """
  Returns the lowest sale price ever observed for this audiobook.
  """
  def lowest_price(%__MODULE__{isbn: isbn}) do
    lowest_price(isbn)
  end

  def lowest_price(isbn) when is_integer(isbn) do
    from(p in PriceObservation,
      where: p.isbn == ^isbn,
      select: min(p.sale_price)
    )
    |> LibroRepo.one()
  end

  @doc """
  Returns the most recent observation when the book was on sale.
  """
  def last_on_sale(%__MODULE__{isbn: isbn}) do
    last_on_sale(isbn)
  end

  def last_on_sale(isbn) when is_integer(isbn) do
    from(p in PriceObservation,
      where: p.isbn == ^isbn and p.on_sale == true,
      order_by: [desc: p.observed_at],
      limit: 1
    )
    |> LibroRepo.one()
  end

  @doc """
  Returns full price history for this audiobook.
  """
  def price_history(%__MODULE__{isbn: isbn}) do
    price_history(isbn)
  end

  def price_history(isbn) when is_integer(isbn) do
    from(p in PriceObservation,
      where: p.isbn == ^isbn,
      order_by: [asc: p.observed_at]
    )
    |> LibroRepo.all()
  end

  @doc """
  Returns the latest price observation for this audiobook.
  """
  def latest_price(%__MODULE__{isbn: isbn}) do
    latest_price(isbn)
  end

  def latest_price(isbn) when is_integer(isbn) do
    from(p in PriceObservation,
      where: p.isbn == ^isbn,
      order_by: [desc: p.observed_at],
      limit: 1
    )
    |> LibroRepo.one()
  end
end
