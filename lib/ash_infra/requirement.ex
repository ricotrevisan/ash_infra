defmodule AshInfra.Requirement do
  @moduledoc """
  A single explainable infrastructure requirement derived from an Ash stack,
  resource, or custom `AshInfra.Intent` extension.

  Requirements describe *what the application needs* (capabilities, extensions,
  env var contracts) rather than operational deployment choices (sizing, HA, VPCs)
  or secret values.
  """

  alias AshInfra.Provenance

  @type kind :: :http | :postgres | :bucket | :email | :secret | :worker | :custom

  @type t :: %__MODULE__{
          kind: kind(),
          name: atom(),
          attributes: map(),
          sources: [Provenance.t()]
        }

  @enforce_keys [:kind, :name]
  defstruct [:kind, :name, attributes: %{}, sources: []]

  @doc """
  Constructs a new requirement.
  """
  @spec new(kind(), atom(), map(), [Provenance.t()]) :: t()
  def new(kind, name, attributes \\ %{}, sources \\ [])
      when is_atom(kind) and is_atom(name) and is_map(attributes) and is_list(sources) do
    %__MODULE__{
      kind: kind,
      name: name,
      attributes: attributes,
      sources: dedupe_sources(sources)
    }
  end

  @doc """
  Merges two requirements with the same `{kind, name}`, combining attributes
  and provenance deterministically.
  """
  @spec merge(t(), t()) :: t()
  def merge(
        %__MODULE__{kind: kind, name: name} = left,
        %__MODULE__{kind: kind, name: name} = right
      ) do
    %__MODULE__{
      kind: kind,
      name: name,
      attributes: merge_attributes(kind, left.attributes, right.attributes),
      sources: dedupe_sources(left.sources ++ right.sources)
    }
  end

  @doc """
  Sorts and deduplicates provenance entries deterministically.
  """
  @spec dedupe_sources([Provenance.t()]) :: [Provenance.t()]
  def dedupe_sources(sources) do
    sources
    |> Enum.uniq()
    |> Enum.sort_by(&Provenance.sort_key/1)
  end

  defp merge_attributes(:postgres, left, right) do
    extensions =
      (Map.get(left, :extensions, []) ++ Map.get(right, :extensions, []))
      |> Enum.map(&normalize_atom/1)
      |> Enum.uniq()
      |> Enum.sort()

    ext_sources =
      merge_extension_sources(
        Map.get(left, :extension_sources, %{}),
        Map.get(right, :extension_sources, %{})
      )

    multitenancy =
      (Map.get(left, :multitenancy, []) ++ Map.get(right, :multitenancy, []))
      |> Enum.uniq()
      |> Enum.sort()

    left
    |> Map.merge(right, fn
      _k, v1, nil -> v1
      _k, nil, v2 -> v2
      _k, _v1, v2 -> v2
    end)
    |> Map.put(:extensions, extensions)
    |> Map.put(:extension_sources, ext_sources)
    |> maybe_put_non_empty(:multitenancy, multitenancy)
  end

  defp merge_attributes(:bucket, left, right) do
    access =
      (Map.get(left, :access, []) ++ Map.get(right, :access, []))
      |> Enum.uniq()
      |> Enum.sort()

    left
    |> Map.merge(right, fn
      :public, v1, v2 -> v1 || v2
      :cors, v1, v2 -> merge_cors(v1, v2)
      _k, v1, nil -> v1
      _k, nil, v2 -> v2
      _k, _v1, v2 -> v2
    end)
    |> maybe_put_non_empty(:access, access)
  end

  defp merge_attributes(:secret, left, right) do
    left
    |> Map.merge(right, fn
      :required, v1, v2 -> v1 || v2
      _k, v1, nil -> v1
      _k, nil, v2 -> v2
      _k, _v1, v2 -> v2
    end)
  end

  defp merge_attributes(_kind, left, right) do
    Map.merge(left, right, fn
      _k, v1, nil -> v1
      _k, nil, v2 -> v2
      _k, v1, v2 when is_list(v1) and is_list(v2) -> Enum.uniq(v1 ++ v2)
      _k, _v1, v2 -> v2
    end)
  end

  defp merge_cors(nil, v2), do: v2
  defp merge_cors(v1, nil), do: v1
  defp merge_cors(false, v2), do: v2
  defp merge_cors(v1, false), do: v1
  defp merge_cors(_v1, v2), do: v2

  defp merge_extension_sources(left, right) do
    Map.merge(left, right, fn _ext, s1, s2 ->
      dedupe_sources(s1 ++ s2)
    end)
  end

  defp maybe_put_non_empty(map, _key, []), do: map
  defp maybe_put_non_empty(map, key, list), do: Map.put(map, key, list)

  defp normalize_atom(val) when is_atom(val), do: val
  defp normalize_atom(val) when is_binary(val), do: String.to_atom(val)
end
