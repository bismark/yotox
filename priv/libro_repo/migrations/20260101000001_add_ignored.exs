defmodule Yotox.LibroRepo.Migrations.AddIgnored do
  use Ecto.Migration

  def change do
    alter table(:audiobooks) do
      add :ignored, :boolean, default: false, null: false
    end
  end
end
