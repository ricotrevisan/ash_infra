defmodule AshInfra.EnvSchema do
  @moduledoc """
  Parses `.env.schema` files (such as `varlock` schemas) to extract declared
  environment variable keys.

  By design, only variable names are extracted — values are immediately discarded
  so secret values never enter AshInfra data structures.
  """

  @key_line_regex ~r/^\s*(?:export\s+)?([A-Z][A-Z0-9_]*)\s*=/

  @doc """
  Reads and parses a `.env.schema` file from disk, returning `{:ok, MapSet.t(String.t())}`
  or `{:error, reason}`.
  """
  @spec parse_file(Path.t()) :: {:ok, MapSet.t(String.t())} | {:error, File.posix()}
  def parse_file(path) when is_binary(path) do
    case File.read(path) do
      {:ok, content} -> {:ok, parse(content)}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Parses `.env.schema` content and returns the set of declared environment variable names.
  """
  @spec parse(String.t()) :: MapSet.t(String.t())
  def parse(content) when is_binary(content) do
    content
    |> String.split(~r/\r?\n/)
    |> Enum.reduce(MapSet.new(), fn line, acc ->
      trimmed = String.trim(line)

      cond do
        trimmed == "" ->
          acc

        String.starts_with?(trimmed, "#") ->
          acc

        true ->
          case Regex.run(@key_line_regex, line) do
            [_, key] -> MapSet.put(acc, key)
            _ -> acc
          end
      end
    end)
  end
end
