defmodule AshInfra.Migrations do
  @moduledoc "Inventory a single, flat Ecto migration directory without evaluating scripts."

  def inventory!(dir) do
    files = File.ls!(dir)

    entries =
      for name <- files, Path.extname(name) == ".exs" do
        path = Path.join(dir, name)

        unless File.lstat!(path).type == :regular and
                 Regex.match?(~r/\A[1-9][0-9]*_[A-Za-z0-9_]+\.exs\z/, name) do
          raise ArgumentError, "expected a regular VERSION_name.exs migration: #{inspect(name)}"
        end

        {version, _} = Integer.parse(name)

        if version > 9_223_372_036_854_775_807,
          do: raise(ArgumentError, "migration version exceeds bigint")

        {version, name, :crypto.hash(:sha256, File.read!(path)) |> Base.encode16(case: :lower)}
      end

    if Enum.any?(files, &(File.lstat!(Path.join(dir, &1)).type != :regular)),
      do: raise(ArgumentError, "nested directories and links are not supported")

    if length(Enum.uniq_by(entries, &elem(&1, 0))) != length(entries),
      do: raise(ArgumentError, "duplicate Ecto migration version")

    Map.new(entries, fn {_, name, digest} -> {name, digest} end)
  end
end
