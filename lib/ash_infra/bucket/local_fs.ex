defmodule AshInfra.Bucket.LocalFS do
  @moduledoc """
  Directory-backed `AshInfra.Bucket` adapter for local development and testing.

  Requires a `:root` directory in its runtime configuration. Rejects path traversal
  attempts (`..` or absolute keys) so objects stay strictly confined under `:root`.
  """

  @behaviour AshInfra.Bucket

  @impl true
  def put(config, key, data, _opts) when is_binary(key) do
    with {:ok, path} <- resolve_path(config, key),
         :ok <- File.mkdir_p(Path.dirname(path)) do
      File.write(path, IO.iodata_to_binary(data))
    end
  end

  @impl true
  def get(config, key) when is_binary(key) do
    with {:ok, path} <- resolve_path(config, key) do
      case File.read(path) do
        {:ok, content} -> {:ok, content}
        {:error, :enoent} -> {:error, :not_found}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @impl true
  def delete(config, key) when is_binary(key) do
    with {:ok, path} <- resolve_path(config, key) do
      case File.rm(path) do
        :ok -> :ok
        {:error, :enoent} -> :ok
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @impl true
  def list(config, opts) do
    prefix = Keyword.get(opts, :prefix, "")

    with {:ok, root} <- fetch_root(config) do
      if File.dir?(root) do
        files =
          root
          |> walk_files()
          |> Enum.map(&Path.relative_to(&1, root))
          |> Enum.filter(&String.starts_with?(&1, prefix))
          |> Enum.sort()

        {:ok, files}
      else
        {:ok, []}
      end
    end
  end

  @impl true
  def validate_config(config, _opts) do
    case fetch_root(config) do
      {:ok, root} ->
        if String.trim(root) != "" do
          :ok
        else
          {:error, "LocalFS bucket :root must be a non-empty directory path"}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp fetch_root(config) do
    cfg = if is_list(config), do: Map.new(config), else: config

    case Map.get(cfg, :root) do
      root when is_binary(root) and byte_size(root) > 0 -> {:ok, Path.expand(root)}
      _ -> {:error, "LocalFS bucket adapter requires a :root directory path"}
    end
  end

  defp resolve_path(config, key) do
    with {:ok, root} <- fetch_root(config),
         :ok <- validate_key(key) do
      expanded = Path.expand(key, root)

      if expanded == root or String.starts_with?(expanded, root <> "/") do
        {:ok, expanded}
      else
        {:error, :invalid_key}
      end
    end
  end

  defp validate_key(""), do: {:error, :invalid_key}

  defp validate_key(key) do
    cond do
      String.starts_with?(key, "/") -> {:error, :invalid_key}
      String.contains?(key, "\0") -> {:error, :invalid_key}
      ".." in Path.split(key) -> {:error, :invalid_key}
      true -> :ok
    end
  end

  defp walk_files(dir) do
    case File.ls(dir) do
      {:ok, entries} ->
        Enum.flat_map(entries, fn entry ->
          full = Path.join(dir, entry)

          if File.dir?(full) do
            walk_files(full)
          else
            [full]
          end
        end)

      {:error, _} ->
        []
    end
  end
end
