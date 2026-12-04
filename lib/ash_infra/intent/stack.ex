defmodule AshInfra.Intent.Stack do
  @moduledoc """
  Built-in `AshInfra.Intent` extractor for explicit `AshInfra.Stack` declarations.
  """

  @behaviour AshInfra.Intent

  alias AshInfra.{Provenance, Requirement}
  alias AshInfra.Stack.Entities.{App, Bucket, Email, Postgres, Secret}
  alias AshInfra.Stack.Info

  @impl true
  def infra_intent(stack) do
    if Info.stack?(stack) do
      entity_reqs =
        stack
        |> Info.capabilities()
        |> Enum.map(&entity_to_requirement(stack, &1))

      schema_secret_reqs =
        required_secrets_from_section(stack)

      entity_reqs ++ schema_secret_reqs
    else
      []
    end
  end

  defp entity_to_requirement(stack, %App{} = app) do
    provenance =
      Provenance.new(
        stack: stack,
        extension: AshInfra.Stack,
        reason: "declared app #{inspect(app.name)}"
      )

    Requirement.new(
      :http,
      app.name,
      %{
        https: app.https,
        port_env: app.port_env,
        domains: Enum.sort_by(app.domains, &inspect/1)
      },
      [provenance]
    )
  end

  defp entity_to_requirement(stack, %Postgres{} = pg) do
    provenance =
      Provenance.new(
        stack: stack,
        extension: AshInfra.Stack,
        reason: "declared postgres #{inspect(pg.name)}"
      )

    extensions = pg.extensions |> Enum.uniq() |> Enum.sort()

    extension_sources =
      Map.new(extensions, fn ext ->
        {ext,
         [
           Provenance.new(
             stack: stack,
             extension: AshInfra.Stack,
             reason: "declared extension #{inspect(ext)} on postgres #{inspect(pg.name)}"
           )
         ]}
      end)

    Requirement.new(
      :postgres,
      pg.name,
      %{
        version: pg.version,
        extensions: extensions,
        extension_sources: extension_sources,
        database_url_env: pg.database_url_env
      },
      [provenance]
    )
  end

  defp entity_to_requirement(stack, %Bucket{} = bucket) do
    provenance =
      Provenance.new(
        stack: stack,
        extension: AshInfra.Stack,
        reason: "declared bucket #{inspect(bucket.name)}"
      )

    attrs =
      %{public: bucket.public, cors: bucket.cors}
      |> maybe_put(:description, bucket.description)

    Requirement.new(:bucket, bucket.name, attrs, [provenance])
  end

  defp entity_to_requirement(stack, %Email{} = email) do
    provenance =
      Provenance.new(
        stack: stack,
        extension: AshInfra.Stack,
        reason: "declared email #{inspect(email.name)}"
      )

    attrs =
      %{domain: email.domain, transport: email.transport}
      |> maybe_put(:from, email.from)

    Requirement.new(:email, email.name, attrs, [provenance])
  end

  defp entity_to_requirement(stack, %Secret{} = secret) do
    provenance =
      Provenance.new(
        stack: stack,
        extension: AshInfra.Stack,
        reason: "declared secret #{inspect(secret.name)} (env: #{secret.env})"
      )

    attrs =
      %{
        env: secret.env,
        required: secret.required,
        source: secret.source
      }
      |> maybe_put(:description, secret.description)

    Requirement.new(:secret, secret.name, attrs, [provenance])
  end

  defp required_secrets_from_section(stack) do
    declared_by_name = Map.new(Info.secrets(stack), &{&1.name, &1})
    default_source = Info.secrets_default_source(stack)

    Info.required_secret_names(stack)
    |> Enum.uniq()
    |> Enum.map(fn name ->
      provenance =
        Provenance.new(
          stack: stack,
          extension: AshInfra.Stack,
          reason: "required in secrets block"
        )

      case Map.get(declared_by_name, name) do
        %Secret{env: env, source: source} ->
          Requirement.new(
            :secret,
            name,
            %{env: env, required: true, source: source},
            [provenance]
          )

        nil ->
          env = name |> Atom.to_string() |> String.upcase()

          Requirement.new(
            :secret,
            name,
            %{env: env, required: true, source: default_source},
            [provenance]
          )
      end
    end)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)
end
