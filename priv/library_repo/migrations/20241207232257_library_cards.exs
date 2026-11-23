defmodule Yotox.LibraryRepo.Migrations.LibraryCards do
  use Ecto.Migration

  def change do
    create table(:library_cards, primary_key: false) do
      add :card_id, :string, null: false, primary_key: true
      add :slug, :string, null: false
      add :title, :string, null: false
      add :added_at, :utc_datetime
      add :cover_printed, :boolean, null: false
      add :author, :string
      add :description, :string
      add :type, :string, null: false
      add :category, :string, null: false
      timestamps()
    end

  end
end
