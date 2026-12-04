defmodule AshInfra.Resource.Info do
  @moduledoc """
  Introspection helpers for `Ash.Resource` modules using `AshInfra.Resource`.
  """

  alias AshInfra.Resource.Entities.{
    RequiresPostgresExtension,
    UsesBucket,
    UsesEmail,
    UsesSecret
  }

  alias Spark.Dsl.Extension

  @spec entities(module()) :: [struct()]
  def entities(resource) do
    if uses_extension?(resource) do
      Extension.get_entities(resource, [:infra])
    else
      []
    end
  end

  @spec uses_buckets(module()) :: [UsesBucket.t()]
  def uses_buckets(resource) do
    entities(resource) |> Enum.filter(&match?(%UsesBucket{}, &1))
  end

  @spec uses_emails(module()) :: [UsesEmail.t()]
  def uses_emails(resource) do
    entities(resource) |> Enum.filter(&match?(%UsesEmail{}, &1))
  end

  @spec uses_secrets(module()) :: [UsesSecret.t()]
  def uses_secrets(resource) do
    entities(resource) |> Enum.filter(&match?(%UsesSecret{}, &1))
  end

  @spec required_postgres_extensions(module()) :: [RequiresPostgresExtension.t()]
  def required_postgres_extensions(resource) do
    entities(resource) |> Enum.filter(&match?(%RequiresPostgresExtension{}, &1))
  end

  @spec uses_extension?(module()) :: boolean()
  def uses_extension?(resource) when is_atom(resource) do
    Code.ensure_loaded?(resource) and
      function_exported?(resource, :spark_dsl_config, 0) and
      AshInfra.Resource in Spark.extensions(resource)
  end
end
