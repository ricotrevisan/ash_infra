defmodule AshInfra.Manifest do
  @moduledoc """
  Emits a deterministic, sorted, zero-secret JSON manifest (`ash_infra.json`)
  from an `AshInfra.Spec`.

  All map keys are encoded using `Jason.OrderedObject` in lexicographical order
  and all arrays are canonically sorted so repeated builds produce byte-identical
  output across BEAM/OTP runs.
  """

  alias AshInfra.{Provenance, Requirement, SecretHygiene, Spec}

  @doc """
  Converts an `AshInfra.Spec` (or `AshInfra.Stack` module) into a canonically
  ordered structure ready for deterministic JSON serialization.
  """
  @spec from_spec(Spec.t() | module(), keyword()) :: Jason.OrderedObject.t()
  def from_spec(stack_module, opts \\ [])

  def from_spec(stack_module, opts) when is_atom(stack_module) do
    stack_module |> Spec.build(opts) |> from_spec(opts)
  end

  def from_spec(%Spec{} = spec, opts) do
    :ok = SecretHygiene.assert_clean!(spec)

    metadata =
      case Keyword.get(opts, :migrations) do
        nil ->
          spec.metadata

        dir ->
          unless length(spec.postgres) == 1,
            do: raise(ArgumentError, "migration export requires exactly one Postgres database")

          Map.put(spec.metadata, :migrations, AshInfra.Migrations.inventory!(dir))
      end

    ordered([
      {"app", atom_to_string_or_nil(spec.app)},
      {"buckets", Enum.map(spec.buckets, &requirement_to_ordered/1)},
      {"custom", Enum.map(spec.custom, &requirement_to_ordered/1)},
      {"domains", Enum.map(spec.domains, &inspect/1)},
      {"emails", Enum.map(spec.emails, &requirement_to_ordered/1)},
      {"http", Enum.map(spec.http, &requirement_to_ordered/1)},
      {"metadata", map_to_ordered(metadata)},
      {"postgres", Enum.map(spec.postgres, &requirement_to_ordered/1)},
      {"resources", Enum.map(spec.resources, &inspect/1)},
      {"schema_version", spec.schema_version},
      {"secrets", Enum.map(spec.secrets, &secret_requirement_to_ordered/1)},
      {"stack", inspect(spec.stack)},
      {"workers", Enum.map(spec.workers, &requirement_to_ordered/1)}
    ])
  end

  @doc """
  Encodes an `AshInfra.Spec` (or stack module) to deterministic pretty-printed JSON.

  Guarantees zero secret values appear in the manifest.
  """
  @spec to_json(Spec.t() | module(), keyword()) :: String.t()
  def to_json(spec_or_stack, opts \\ []) do
    pretty = Keyword.get(opts, :pretty, true)
    manifest = from_spec(spec_or_stack, opts)
    json = Jason.encode!(manifest, pretty: pretty)
    json <> "\n"
  end

  @doc """
  Writes the deterministic JSON manifest to `output_path`.
  """
  @spec write(Spec.t() | module(), Path.t(), keyword()) :: :ok | {:error, File.posix()}
  def write(spec_or_stack, output_path \\ "ash_infra.json", opts \\ []) do
    json = to_json(spec_or_stack, opts)

    with :ok <- File.mkdir_p(Path.dirname(output_path)) do
      File.write(output_path, json)
    end
  end

  defp requirement_to_ordered(%Requirement{} = req) do
    ordered([
      {"attributes", sanitize_attributes(req.attributes)},
      {"kind", Atom.to_string(req.kind)},
      {"name", Atom.to_string(req.name)},
      {"sources", Enum.map(req.sources, &provenance_to_ordered/1)}
    ])
  end

  defp secret_requirement_to_ordered(%Requirement{} = req) do
    # Explicitly whitelist safe secret contract fields only (never secret values)
    safe_attrs =
      req.attributes
      |> Map.take([:env, :required, :source, :description])

    ordered([
      {"attributes", sanitize_attributes(safe_attrs)},
      {"kind", "secret"},
      {"name", Atom.to_string(req.name)},
      {"sources", Enum.map(req.sources, &provenance_to_ordered/1)}
    ])
  end

  defp sanitize_attributes(attrs) when is_map(attrs) do
    attrs
    |> Enum.map(fn {k, v} -> {to_string(k), canonical_value(v)} end)
    |> Enum.sort_by(&elem(&1, 0))
    |> ordered()
  end

  defp canonical_value(%Provenance{} = p), do: provenance_to_ordered(p)

  defp canonical_value(map) when is_map(map) do
    map_to_ordered(map)
  end

  defp canonical_value(list) when is_list(list) do
    Enum.map(list, &canonical_value/1)
  end

  defp canonical_value(val)
       when is_boolean(val) or is_nil(val) or is_number(val) or is_binary(val),
       do: val

  defp canonical_value(atom) when is_atom(atom) do
    str = Atom.to_string(atom)

    if String.starts_with?(str, "Elixir.") do
      inspect(atom)
    else
      str
    end
  end

  defp map_to_ordered(map) when is_map(map) do
    map
    |> Enum.map(fn {k, v} -> {to_string(k), canonical_value(v)} end)
    |> Enum.sort_by(&elem(&1, 0))
    |> ordered()
  end

  defp provenance_to_ordered(%Provenance{} = p) do
    p
    |> Provenance.to_map()
    |> Enum.sort_by(&elem(&1, 0))
    |> ordered()
  end

  defp ordered(pairs) do
    Jason.OrderedObject.new(pairs)
  end

  defp atom_to_string_or_nil(nil), do: nil
  defp atom_to_string_or_nil(atom) when is_atom(atom), do: Atom.to_string(atom)
end
