defmodule AshInfra.Intent.AshExtensions do
  @moduledoc """
  Built-in `AshInfra.Intent` extractor that safely introspects `Ash.Resource`
  metadata without requiring optional Ash packages (`ash_postgres`, `ash_oban`,
  `ash_authentication`) to be installed.

  Automatically inspects:
  - `Ash.Type.CiString` attributes -> PostgreSQL `:citext` extension requirement
  - Multitenancy `:context` strategy -> PostgreSQL schema multitenancy metadata
  - `AshPostgres.DataLayer` (if loaded) -> repo & `installed_extensions/0`
  - `AshOban` (if loaded on resource) -> `:worker` and `:postgres` requirements
  - `AshAuthentication` (if loaded on resource) -> `:secret` (`:token_signing_secret`) requirement
  - Any Spark extension on the resource implementing `AshInfra.Intent`
  """

  @behaviour AshInfra.Intent

  alias AshInfra.{Intent, Provenance, Requirement}

  @impl true
  def infra_intent(resource) do
    if ash_resource?(resource) do
      ci_string_requirements(resource) ++
        multitenancy_requirements(resource) ++
        postgres_data_layer_requirements(resource) ++
        oban_requirements(resource) ++
        authentication_requirements(resource) ++
        custom_extension_requirements(resource)
    else
      []
    end
  end

  defp ash_resource?(module) when is_atom(module) do
    Code.ensure_loaded?(module) and
      function_exported?(module, :spark_is, 0) and
      module.spark_is() == Ash.Resource
  end

  defp ci_string_requirements(resource) do
    ci_attrs =
      resource
      |> Ash.Resource.Info.attributes()
      |> Enum.filter(fn attr ->
        attr.type in [Ash.Type.CiString, :ci_string]
      end)

    Enum.map(ci_attrs, fn attr ->
      provenance =
        Provenance.new(
          resource: resource,
          extension: __MODULE__,
          reason: "attribute #{inspect(attr.name)} uses Ash.Type.CiString"
        )

      Requirement.new(
        :postgres,
        :db,
        %{
          extensions: [:citext],
          extension_sources: %{citext: [provenance]},
          __default_database__: true
        },
        [provenance]
      )
    end)
  end

  defp multitenancy_requirements(resource) do
    case Ash.Resource.Info.multitenancy_strategy(resource) do
      :context ->
        provenance =
          Provenance.new(
            resource: resource,
            extension: __MODULE__,
            reason: "uses :context (schema-based) multitenancy"
          )

        [
          Requirement.new(
            :postgres,
            :db,
            %{multitenancy: [:context], __default_database__: true},
            [provenance]
          )
        ]

      _ ->
        []
    end
  end

  defp postgres_data_layer_requirements(resource) do
    data_layer = Ash.Resource.Info.data_layer(resource)

    if postgres_data_layer?(data_layer) do
      repo = extract_postgres_repo(resource, data_layer)
      extensions = extract_repo_extensions(repo)

      base_provenance =
        Provenance.new(
          resource: resource,
          extension: data_layer,
          reason: "uses #{inspect(data_layer)}"
        )

      ext_sources =
        Map.new(extensions, fn ext ->
          {ext,
           [
             Provenance.new(
               resource: resource,
               extension: data_layer,
               reason: "repo #{inspect(repo)} declares installed extension #{inspect(ext)}"
             )
           ]}
        end)

      attrs =
        %{extensions: extensions, extension_sources: ext_sources, __default_database__: true}
        |> maybe_put(:repo, repo)

      [Requirement.new(:postgres, :db, attrs, [base_provenance])]
    else
      []
    end
  end

  defp postgres_data_layer?(nil), do: false

  defp postgres_data_layer?(data_layer) when is_atom(data_layer) do
    data_layer == AshPostgres.DataLayer or
      String.ends_with?(Atom.to_string(data_layer), "Postgres.DataLayer")
  end

  defp extract_postgres_repo(resource, data_layer) do
    info_mod = Module.concat(data_layer, Info)

    if Code.ensure_loaded?(info_mod) and function_exported?(info_mod, :repo, 1) do
      apply(info_mod, :repo, [resource])
    else
      nil
    end
  rescue
    _ -> nil
  end

  defp extract_repo_extensions(nil), do: []

  defp extract_repo_extensions(repo) when is_atom(repo) do
    if Code.ensure_loaded?(repo) and function_exported?(repo, :installed_extensions, 0) do
      repo.installed_extensions()
      |> List.wrap()
      |> Enum.flat_map(&normalize_pg_extension/1)
      |> Enum.uniq()
      |> Enum.sort()
    else
      []
    end
  rescue
    _ -> []
  end

  defp normalize_pg_extension("ash-functions"), do: []
  defp normalize_pg_extension(ext) when is_binary(ext), do: [String.to_atom(ext)]

  defp normalize_pg_extension(ext) when is_atom(ext) do
    # Skip AshPostgres custom function modules like Elixir.AshPostgres.Functions...
    if String.starts_with?(Atom.to_string(ext), "Elixir.") do
      []
    else
      [ext]
    end
  end

  defp normalize_pg_extension(_), do: []

  defp oban_requirements(resource) do
    extensions = Spark.extensions(resource)

    if Enum.any?(extensions, &module_matches?(&1, "AshOban")) do
      provenance =
        Provenance.new(
          resource: resource,
          extension: AshOban,
          reason: "uses AshOban background jobs"
        )

      [
        Requirement.new(:worker, :oban, %{engine: :oban}, [provenance]),
        Requirement.new(:postgres, :db, %{__default_database__: true}, [provenance])
      ]
    else
      []
    end
  end

  defp authentication_requirements(resource) do
    extensions = Spark.extensions(resource)

    if Enum.any?(extensions, &module_matches?(&1, "AshAuthentication")) do
      provenance =
        Provenance.new(
          resource: resource,
          extension: AshAuthentication,
          reason: "uses AshAuthentication"
        )

      [
        Requirement.new(
          :secret,
          :token_signing_secret,
          %{env: "TOKEN_SIGNING_SECRET", required: true},
          [provenance]
        )
      ]
    else
      []
    end
  end

  defp custom_extension_requirements(resource) do
    resource
    |> Spark.extensions()
    |> Enum.reject(&(&1 in [AshInfra.Resource, AshInfra.Intent.Resource, __MODULE__]))
    |> Enum.filter(&Intent.intent_module?/1)
    |> Enum.flat_map(&Intent.extract(&1, resource))
  end

  defp module_matches?(mod, suffix) when is_atom(mod) do
    name = Atom.to_string(mod)
    name == "Elixir." <> suffix or String.ends_with?(name, "." <> suffix)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)
end
