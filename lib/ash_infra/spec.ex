defmodule AshInfra.Spec do
  @moduledoc """
  The canonical, explainable infrastructure requirement specification (`InfraSpec`)
  derived from an `AshInfra.Stack`, its Ash domains/resources, and any registered
  `AshInfra.Intent` extractors.

  Every requirement carries full `%AshInfra.Provenance{}` tracking so operators
  and tools can inspect *why* any capability or Postgres extension is needed.
  """

  alias AshInfra.{Intent, Provenance, Requirement}
  alias AshInfra.Stack.Info

  @schema_version 1

  @type t :: %__MODULE__{
          schema_version: pos_integer(),
          stack: module(),
          app: atom() | nil,
          domains: [module()],
          resources: [module()],
          http: [Requirement.t()],
          postgres: [Requirement.t()],
          buckets: [Requirement.t()],
          emails: [Requirement.t()],
          secrets: [Requirement.t()],
          workers: [Requirement.t()],
          custom: [Requirement.t()],
          metadata: map()
        }

  defstruct schema_version: @schema_version,
            stack: nil,
            app: nil,
            domains: [],
            resources: [],
            http: [],
            postgres: [],
            buckets: [],
            emails: [],
            secrets: [],
            workers: [],
            custom: [],
            metadata: %{}

  @doc """
  Returns the current spec/manifest schema version.
  """
  @spec schema_version() :: pos_integer()
  def schema_version, do: @schema_version

  @doc """
  Builds an explainable `%AshInfra.Spec{}` from `stack_module`.

  ## Options

  - `:intents` - additional `AshInfra.Intent` modules to run against each resource and stack
  - `:extra_resources` - extra `Ash.Resource` modules to inspect in addition to stack domains
  """
  @spec build(module(), keyword()) :: t()
  def build(stack_module, opts \\ []) when is_atom(stack_module) do
    unless Info.stack?(stack_module) do
      raise ArgumentError, "#{inspect(stack_module)} does not use AshInfra.Stack"
    end

    domains =
      stack_module
      |> Info.domains()
      |> Enum.uniq()
      |> Enum.sort_by(&inspect/1)

    extra_resources = Keyword.get(opts, :extra_resources, [])

    resources =
      domains
      |> Enum.flat_map(&domain_resources/1)
      |> Kernel.++(extra_resources)
      |> Enum.uniq()
      |> Enum.sort_by(&inspect/1)

    custom_intents =
      (Info.intents(stack_module) ++ Keyword.get(opts, :intents, []))
      |> Enum.uniq()

    stack_reqs = Intent.extract(AshInfra.Intent.Stack, stack_module)

    primary_pg_name =
      case Enum.find(stack_reqs, &(&1.kind == :postgres)) do
        %Requirement{name: name} -> name
        nil -> :db
      end

    resource_intents = [AshInfra.Intent.Resource, AshInfra.Intent.AshExtensions | custom_intents]

    resource_reqs =
      for resource <- resources,
          intent_mod <- resource_intents,
          req <- Intent.extract(intent_mod, resource) do
        normalize_resource_req(req, primary_pg_name)
      end

    stack_custom_reqs =
      for intent_mod <- custom_intents,
          req <- Intent.extract(intent_mod, stack_module) do
        req
      end

    merged =
      (stack_reqs ++ resource_reqs ++ stack_custom_reqs)
      |> merge_requirements()

    primary_app =
      case Info.apps(stack_module) do
        [first | _] -> first.name
        [] -> nil
      end

    %__MODULE__{
      schema_version: @schema_version,
      stack: stack_module,
      app: primary_app,
      domains: domains,
      resources: resources,
      http: filter_kind(merged, :http),
      postgres: filter_kind(merged, :postgres),
      buckets: filter_kind(merged, :bucket),
      emails: filter_kind(merged, :email),
      secrets: filter_kind(merged, :secret),
      workers: filter_kind(merged, :worker),
      custom: filter_kind(merged, :custom),
      metadata: %{
        secrets_schema_path: Info.secrets_schema_path(stack_module)
      }
    }
  end

  @doc """
  Returns all requirements in deterministic `{kind, name}` order.
  """
  @spec all_requirements(t()) :: [Requirement.t()]
  def all_requirements(%__MODULE__{} = spec) do
    spec.http ++
      spec.postgres ++
      spec.buckets ++
      spec.emails ++
      spec.secrets ++
      spec.workers ++
      spec.custom
  end

  @doc """
  Fetches a single requirement by `kind` and `name`.
  """
  @spec get(t(), Requirement.kind(), atom()) :: Requirement.t() | nil
  def get(%__MODULE__{} = spec, kind, name) do
    spec
    |> list_for_kind(kind)
    |> Enum.find(&(&1.name == name))
  end

  @doc """
  Returns the provenance entries explaining why `{kind, name}` is required.
  """
  @spec explain(t(), Requirement.kind(), atom()) :: [Provenance.t()]
  def explain(%__MODULE__{} = spec, kind, name) do
    case get(spec, kind, name) do
      %Requirement{sources: sources} -> sources
      nil -> []
    end
  end

  @doc """
  Returns the provenance entries explaining why a PostgreSQL extension is required.
  """
  @spec explain_postgres_extension(t(), atom(), atom()) :: [Provenance.t()]
  def explain_postgres_extension(%__MODULE__{} = spec, db_name \\ :db, extension) do
    case get(spec, :postgres, db_name) do
      %Requirement{attributes: %{extension_sources: sources_map}} ->
        Map.get(sources_map, extension, [])

      _ ->
        []
    end
  end

  defp list_for_kind(spec, :http), do: spec.http
  defp list_for_kind(spec, :postgres), do: spec.postgres
  defp list_for_kind(spec, :bucket), do: spec.buckets
  defp list_for_kind(spec, :email), do: spec.emails
  defp list_for_kind(spec, :secret), do: spec.secrets
  defp list_for_kind(spec, :worker), do: spec.workers
  defp list_for_kind(spec, :custom), do: spec.custom
  defp list_for_kind(_spec, _other), do: []

  defp domain_resources(domain) when is_atom(domain) do
    if Code.ensure_loaded?(domain) and function_exported?(domain, :spark_is, 0) and
         domain.spark_is() == Ash.Domain do
      Ash.Domain.Info.resources(domain)
    else
      []
    end
  end

  defp normalize_resource_req(
         %Requirement{kind: :postgres, attributes: %{__default_database__: true} = attrs} = req,
         primary_pg_name
       ) do
    %{req | name: primary_pg_name, attributes: Map.delete(attrs, :__default_database__)}
  end

  defp normalize_resource_req(req, _primary_pg_name), do: req

  defp merge_requirements(reqs) do
    reqs
    |> Enum.reduce(%{}, fn %Requirement{kind: kind, name: name} = req, acc ->
      key = {kind, name}
      Map.update(acc, key, req, &Requirement.merge(&1, req))
    end)
    |> Map.values()
    |> Enum.sort_by(fn %Requirement{kind: kind, name: name} ->
      {Atom.to_string(kind), Atom.to_string(name)}
    end)
  end

  defp filter_kind(reqs, :custom) do
    known = [:http, :postgres, :bucket, :email, :secret, :worker]

    reqs
    |> Enum.reject(&(&1.kind in known))
    |> Enum.sort_by(&Atom.to_string(&1.name))
  end

  defp filter_kind(reqs, kind) do
    reqs
    |> Enum.filter(&(&1.kind == kind))
    |> Enum.sort_by(&Atom.to_string(&1.name))
  end
end
