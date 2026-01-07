defmodule Yotox.LibroRepo.Migrations.AddPriceFieldsToAudiobooks do
  use Ecto.Migration

  def up do
    # Add new price columns to audiobooks
    alter table(:audiobooks) do
      # Current price
      add :sale_price, :decimal, precision: 10, scale: 2
      add :retail_price, :decimal, precision: 10, scale: 2
      add :on_sale, :boolean, default: false
      add :price_updated_at, :utc_datetime

      # Lowest ever
      add :lowest_price, :decimal, precision: 10, scale: 2
      add :lowest_price_at, :utc_datetime

      # Last sale (when currently off-sale)
      add :last_sale_price, :decimal, precision: 10, scale: 2
      add :last_sale_at, :utc_datetime
    end

    flush()

    # Populate from existing price_observations
    execute """
    UPDATE audiobooks SET
      sale_price = (
        SELECT sale_price FROM price_observations
        WHERE price_observations.isbn = audiobooks.isbn
        ORDER BY observed_at DESC LIMIT 1
      ),
      retail_price = (
        SELECT retail_price FROM price_observations
        WHERE price_observations.isbn = audiobooks.isbn
        ORDER BY observed_at DESC LIMIT 1
      ),
      on_sale = (
        SELECT on_sale FROM price_observations
        WHERE price_observations.isbn = audiobooks.isbn
        ORDER BY observed_at DESC LIMIT 1
      ),
      price_updated_at = (
        SELECT observed_at FROM price_observations
        WHERE price_observations.isbn = audiobooks.isbn
        ORDER BY observed_at DESC LIMIT 1
      ),
      lowest_price = (
        SELECT MIN(sale_price) FROM price_observations
        WHERE price_observations.isbn = audiobooks.isbn
      ),
      lowest_price_at = (
        SELECT observed_at FROM price_observations
        WHERE price_observations.isbn = audiobooks.isbn
        AND sale_price = (
          SELECT MIN(sale_price) FROM price_observations p2
          WHERE p2.isbn = audiobooks.isbn
        )
        ORDER BY observed_at ASC LIMIT 1
      ),
      last_sale_price = (
        SELECT sale_price FROM price_observations
        WHERE price_observations.isbn = audiobooks.isbn
        AND on_sale = 1
        ORDER BY observed_at DESC LIMIT 1
      ),
      last_sale_at = (
        SELECT observed_at FROM price_observations
        WHERE price_observations.isbn = audiobooks.isbn
        AND on_sale = 1
        ORDER BY observed_at DESC LIMIT 1
      )
    """

    # Drop price_observations table
    drop table(:price_observations)
  end

  def down do
    # Recreate price_observations table
    create table(:price_observations) do
      add :isbn, references(:audiobooks, column: :isbn, type: :integer), null: false
      add :sale_price, :decimal, precision: 10, scale: 2, null: false
      add :retail_price, :decimal, precision: 10, scale: 2, null: false
      add :on_sale, :boolean, default: false
      add :observed_at, :utc_datetime, null: false
    end

    # Remove price columns from audiobooks
    alter table(:audiobooks) do
      remove :sale_price
      remove :retail_price
      remove :on_sale
      remove :price_updated_at
      remove :lowest_price
      remove :lowest_price_at
      remove :last_sale_price
      remove :last_sale_at
    end
  end
end
