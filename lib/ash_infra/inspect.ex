defmodule AshInfra.Inspect do
  @moduledoc """
  Human-readable, explainable inspection renderer for an `AshInfra.Spec`.
  """

  alias AshInfra.{Provenance, Requirement, Spec}

  @doc """
  Formats an `AshInfra.Spec` (or stack module) as a clean multi-line report showing
  every derived requirement and its Ash provenance.
  """
  @spec format(Spec.t() | module(), keyword()) :: String.t()
  def format(stack_module, opts \\ [])

  def format(stack_module, opts) when is_atom(stack_module) do
    stack_module |> Spec.build(opts) |> format(opts)
  end

  def format(%Spec{} = spec, _opts) do
    header = [
      "AshInfra Spec (schema v#{spec.schema_version})",
      "Stack:     #{inspect(spec.stack)}",
      "App:       #{inspect(spec.app)}",
      "Domains:   #{format_modules(spec.domains)}",
      "Resources: #{format_modules(spec.resources)}"
    ]

    sections =
      [
        format_section("HTTP / Apps", spec.http),
        format_section("PostgreSQL", spec.postgres),
        format_section("Buckets", spec.buckets),
        format_section("Email", spec.emails),
        format_section("Secrets (names only)", spec.secrets),
        format_section("Workers", spec.workers),
        format_section("Custom", spec.custom)
      ]
      |> Enum.reject(&is_nil/1)

    (Enum.join(header, "\n") <> "\n\n" <> Enum.join(sections, "\n\n"))
    |> String.trim_trailing()
    |> Kernel.<>("\n")
  end

  defp format_modules([]), do: "(none)"
  defp format_modules(mods), do: Enum.map_join(mods, ", ", &inspect/1)

  defp format_section(_title, []), do: nil

  defp format_section(title, requirements) do
    body =
      Enum.map_join(requirements, "\n", fn %Requirement{} = req ->
        attrs_summary = format_attrs(req.kind, req.attributes)

        sources_lines =
          req.sources
          |> format_sources_condensed()
          |> Enum.map(fn line -> "      <- #{line}" end)

        ext_lines = format_postgres_ext_provenance(req)

        (["  * #{req.name}#{attrs_summary}"] ++ sources_lines ++ ext_lines)
        |> Enum.join("\n")
      end)

    "#{title}:\n#{body}"
  end

  @condense_threshold 5
  @condense_sample_size 3

  defp format_sources_condensed(sources) do
    {resource_only, other} =
      Enum.split_with(sources, fn %Provenance{resource: r, stack: s} ->
        not is_nil(r) and is_nil(s)
      end)

    grouped_resource_lines =
      resource_only
      |> Enum.group_by(fn %Provenance{extension: ext, reason: reason} -> {ext, reason} end)
      |> Enum.sort_by(fn {{ext, reason}, _list} -> {inspect(ext), reason || ""} end)
      |> Enum.flat_map(fn
        {{_ext, _reason}, list} when length(list) <= @condense_threshold ->
          Enum.map(list, &Provenance.format/1)

        {{ext, reason}, list} ->
          sorted = Enum.sort_by(list, &Provenance.sort_key/1)

          sample =
            sorted
            |> Enum.take(@condense_sample_size)
            |> Enum.map_join(", ", &inspect(&1.resource))

          rest = length(sorted) - @condense_sample_size
          via = if ext, do: " via #{inspect(ext)}", else: ""
          reason_str = if is_binary(reason) and reason != "", do: " (#{reason})", else: ""
          ["#{sample}, and #{rest} more resources#{via}#{reason_str}"]
      end)

    other_lines = Enum.map(other, &Provenance.format/1)
    other_lines ++ grouped_resource_lines
  end

  defp format_attrs(:postgres, attrs) do
    version = Map.get(attrs, :version)
    exts = Map.get(attrs, :extensions, [])
    mt = Map.get(attrs, :multitenancy, [])

    parts =
      [
        version && "version=#{version}",
        exts != [] && "extensions=#{inspect(exts)}",
        mt != [] && "multitenancy=#{inspect(mt)}"
      ]
      |> Enum.filter(& &1)

    if parts == [], do: "", else: " (" <> Enum.join(parts, ", ") <> ")"
  end

  defp format_attrs(:secret, attrs) do
    env = Map.get(attrs, :env)
    required = Map.get(attrs, :required, true)
    source = Map.get(attrs, :source)

    parts =
      [
        env && "env=#{env}",
        "required=#{required}",
        source && "source=#{source}"
      ]
      |> Enum.filter(& &1)

    " (" <> Enum.join(parts, ", ") <> ")"
  end

  defp format_attrs(_kind, attrs) when map_size(attrs) == 0, do: ""

  defp format_attrs(_kind, attrs) do
    pairs =
      attrs
      |> Map.drop([:extension_sources, :domains])
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_join(", ", fn {k, v} -> "#{k}=#{inspect(v)}" end)

    if pairs == "", do: "", else: " (" <> pairs <> ")"
  end

  defp format_postgres_ext_provenance(%Requirement{
         kind: :postgres,
         attributes: %{extension_sources: ext_sources}
       })
       when map_size(ext_sources) > 0 do
    ext_sources
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {ext, sources} ->
      "      ext #{inspect(ext)} <- #{Enum.join(format_sources_condensed(sources), "; ")}"
    end)
  end

  defp format_postgres_ext_provenance(_), do: []
end
