defmodule Yotox.LibroRepo.Migrations.AddIgnoreReason do
  use Ecto.Migration

  def change do
    alter table(:audiobooks) do
      add :ignore_reason, :string
    end

    # Set existing ignored books to "manual"
    execute "UPDATE audiobooks SET ignore_reason = 'manual' WHERE ignored = 1", ""
  end
end
