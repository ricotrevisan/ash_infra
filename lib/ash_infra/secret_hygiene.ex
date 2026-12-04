defmodule AshInfra.SecretHygiene do
  @moduledoc false

  alias AshInfra.{Provenance, Requirement, Spec}

  @forbidden_keys MapSet.new([
                    "value",
                    "secret_value",
                    "password",
                    "token",
                    "api_key",
                    "api_token",
                    "access_token",
                    "refresh_token",
                    "auth_token",
                    "bearer_token",
                    "secret_access_key",
                    "private_key",
                    "authorization"
                  ])

  @doc """
  Recursively finds all paths to forbidden secret-value keys inside `term`
  (including nested maps, keyword lists, and maps inside lists).
  Never returns or echoes any values.
  """
  @spec forbidden_key_paths(term()) :: [String.t()]
  def forbidden_key_paths(term) do
    term
    |> walk([])
    |> Enum.reverse()
    |> Enum.uniq()
  end

  @doc """
  Raises `ArgumentError` if any requirement in `spec` contains a forbidden
  secret-value key at any nesting depth. Never echoes values.
  """
  @spec assert_clean!(Spec.t()) :: :ok
  def assert_clean!(%Spec{} = spec) do
    violations =
      spec
      |> Spec.all_requirements()
      |> Enum.flat_map(fn %Requirement{kind: kind, name: name, attributes: attrs} ->
        attrs
        |> forbidden_key_paths()
        |> Enum.map(fn path -> "#{kind}:#{name}.#{path}" end)
      end)

    case violations do
      [] ->
        :ok

      paths ->
        raise ArgumentError,
              "Forbidden secret-value key(s) detected in AshInfra.Spec (values redacted): #{Enum.join(paths, ", ")}"
    end
  end

  defp walk(%Provenance{}, _path), do: []

  defp walk(%_{} = struct, path) do
    struct
    |> Map.from_struct()
    |> walk(path)
  end

  defp walk(map, path) when is_map(map) do
    map
    |> Enum.sort_by(fn {k, _v} -> to_string(k) end)
    |> Enum.reduce([], fn {k, v}, acc ->
      key_str = to_string(k)
      next_path = path ++ [key_str]

      acc =
        if MapSet.member?(@forbidden_keys, String.downcase(key_str)) do
          [format_path(next_path) | acc]
        else
          acc
        end

      walk(v, next_path) ++ acc
    end)
  end

  defp walk(list, path) when is_list(list) do
    if Keyword.keyword?(list) and list != [] do
      Enum.reduce(list, [], fn {k, v}, acc ->
        key_str = to_string(k)
        next_path = path ++ [key_str]

        acc =
          if MapSet.member?(@forbidden_keys, String.downcase(key_str)) do
            [format_path(next_path) | acc]
          else
            acc
          end

        walk(v, next_path) ++ acc
      end)
    else
      list
      |> Enum.with_index()
      |> Enum.reduce([], fn {item, idx}, acc ->
        walk(item, path ++ ["[#{idx}]"]) ++ acc
      end)
    end
  end

  defp walk(tuple, path) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> walk(path)
  end

  defp walk(_scalar, _path), do: []

  defp format_path(segments) do
    Enum.reduce(segments, "", fn
      "[" <> _ = idx, "" -> idx
      "[" <> _ = idx, acc -> acc <> idx
      seg, "" -> seg
      seg, acc -> acc <> "." <> seg
    end)
  end
end
