defmodule Yotox.ClubRepo.Migrations.ClubLibrary do
  use Ecto.Migration

  def change do
    create table(:cards, primary_key: false) do
      add :card_id, :string, primary_key: true, null: false
      add :title, :string, null: false
      add :au, :utc_datetime
      add :ca, :utc_datetime
      add :eu, :utc_datetime
      add :uk, :utc_datetime
      add :us, :utc_datetime
    end

    create table(:card_history, primary_key: false) do
      add :card_id, :string, null: false
      add :title, :string, null: false
      add :au, :utc_datetime
      add :ca, :utc_datetime
      add :eu, :utc_datetime
      add :uk, :utc_datetime
      add :us, :utc_datetime
      add :action, :string, check: %{name: "action_type", expr: "action IN ('add', 'remove', 'update')"}, null: false
      timestamps(updated_at: false)
    end

    create index(:card_history, [:card_id, :inserted_at], unique: true)

  end
end
