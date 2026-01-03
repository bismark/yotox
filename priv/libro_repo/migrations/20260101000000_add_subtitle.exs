defmodule Yotox.LibroRepo.Migrations.AddSubtitle do
  use Ecto.Migration

  def change do
    alter table(:audiobooks) do
      add :subtitle, :string
    end
  end
end
