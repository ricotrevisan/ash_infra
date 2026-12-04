defmodule AshInfra.Intent.Resource do
  @moduledoc """
  Built-in `AshInfra.Intent` extractor for `Ash.Resource` modules using `AshInfra.Resource`.
  """

  @behaviour AshInfra.Intent

  alias AshInfra.{Provenance, Requirement}

  alias AshInfra.Resource.Entities.{
    RequiresPostgresExtension,
    UsesBucket,
    UsesEmail,
    UsesSecret
  }

  alias AshInfra.Resource.Info

  @impl true
  def infra_intent(resource) do
    if Info.uses_extension?(resource) do
      resource
      |> Info.entities()
      |> Enum.map(&entity_to_requirement(resource, &1))
    else
      []
    end
  end

  defp entity_to_requirement(resource, %UsesBucket{} = bucket) do
    access = bucket.access |> Enum.uniq() |> Enum.sort()

    provenance =
      Provenance.new(
        resource: resource,
        extension: AshInfra.Resource,
        reason:
          bucket.reason || "uses_bucket #{inspect(bucket.name)} (access: #{inspect(access)})"
      )

    Requirement.new(:bucket, bucket.name, %{access: access}, [provenance])
  end

  defp entity_to_requirement(resource, %UsesEmail{} = email) do
    provenance =
      Provenance.new(
        resource: resource,
        extension: AshInfra.Resource,
        reason: email.reason || "uses_email #{inspect(email.name)}"
      )

    Requirement.new(:email, email.name, %{}, [provenance])
  end

  defp entity_to_requirement(resource, %UsesSecret{} = secret) do
    provenance =
      Provenance.new(
        resource: resource,
        extension: AshInfra.Resource,
        reason: secret.reason || "uses_secret #{inspect(secret.name)}"
      )

    Requirement.new(:secret, secret.name, %{required: secret.required}, [provenance])
  end

  defp entity_to_requirement(resource, %RequiresPostgresExtension{} = ext) do
    provenance =
      Provenance.new(
        resource: resource,
        extension: AshInfra.Resource,
        reason: ext.reason || "requires_postgres_extension #{inspect(ext.name)}"
      )

    {db_name, attrs} =
      case ext.database do
        nil ->
          {:db,
           %{
             extensions: [ext.name],
             extension_sources: %{ext.name => [provenance]},
             __default_database__: true
           }}

        explicit_db ->
          {explicit_db,
           %{
             extensions: [ext.name],
             extension_sources: %{ext.name => [provenance]}
           }}
      end

    Requirement.new(:postgres, db_name, attrs, [provenance])
  end
end
