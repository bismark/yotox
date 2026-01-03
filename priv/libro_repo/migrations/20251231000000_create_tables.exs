defmodule Yotox.LibroRepo.Migrations.CreateTables do
  use Ecto.Migration

  def change do
    create table(:audiobooks, primary_key: false) do
      add :isbn, :bigint, primary_key: true
      add :title, :string, null: false
      add :author, :string
      add :language, :string
      add :series_name, :string
      add :series_num, :string
      add :description, :text
      add :link, :string
      add :duration_seconds, :integer
      add :last_fetched_at, :utc_datetime

      timestamps()
    end

    create table(:price_observations) do
      add :isbn, references(:audiobooks, column: :isbn, type: :bigint), null: false
      add :sale_price, :decimal, precision: 10, scale: 2
      add :retail_price, :decimal, precision: 10, scale: 2
      add :on_sale, :boolean, default: false
      add :observed_at, :utc_datetime, null: false
    end

    create index(:price_observations, [:isbn])
    create index(:price_observations, [:isbn, :observed_at])
  end
end
