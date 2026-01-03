defmodule Yotox.LibroRepo.Migrations.AddNotNullToPriceObservations do
  use Ecto.Migration

  import Ecto.Query

  def up do
    # Delete any rows with null prices first
    from(p in "price_observations", where: is_nil(p.sale_price))
    |> repo().delete_all()

    # Create new table with NOT NULL constraints
    create table(:price_observations_new) do
      add :isbn, references(:audiobooks, column: :isbn, type: :integer), null: false
      add :sale_price, :decimal, precision: 10, scale: 2, null: false
      add :retail_price, :decimal, precision: 10, scale: 2, null: false
      add :on_sale, :boolean, default: false
      add :observed_at, :utc_datetime, null: false
    end

    flush()

    # Copy data
    repo().insert_all(
      "price_observations_new",
      from(p in "price_observations",
        select: %{
          id: p.id,
          isbn: p.isbn,
          sale_price: p.sale_price,
          retail_price: p.retail_price,
          on_sale: p.on_sale,
          observed_at: p.observed_at
        }
      )
    )

    drop table(:price_observations)
    rename table(:price_observations_new), to: table(:price_observations)

    create index(:price_observations, [:isbn])
    create index(:price_observations, [:isbn, :observed_at])
  end

  def down do
    create table(:price_observations_new) do
      add :isbn, references(:audiobooks, column: :isbn, type: :integer), null: false
      add :sale_price, :decimal, precision: 10, scale: 2
      add :retail_price, :decimal, precision: 10, scale: 2
      add :on_sale, :boolean, default: false
      add :observed_at, :utc_datetime, null: false
    end

    flush()

    repo().insert_all(
      "price_observations_new",
      from(p in "price_observations",
        select: %{
          id: p.id,
          isbn: p.isbn,
          sale_price: p.sale_price,
          retail_price: p.retail_price,
          on_sale: p.on_sale,
          observed_at: p.observed_at
        }
      )
    )

    drop table(:price_observations)
    rename table(:price_observations_new), to: table(:price_observations)

    create index(:price_observations, [:isbn])
    create index(:price_observations, [:isbn, :observed_at])
  end
end
