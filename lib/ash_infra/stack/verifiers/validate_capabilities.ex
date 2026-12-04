defmodule AshInfra.Stack.Verifiers.ValidateCapabilities do
  @moduledoc """
  Compile-time Spark verifier for `AshInfra.Stack` modules.

  Validates:
  - No duplicate capability names within each capability kind (`app`, `postgres`, `bucket`, `email`, `secret`)
  - Non-empty, valid environment variable names for `port_env`, `database_url_env`, and `secret.env`
  - Non-empty domain string on `email` entities and valid `version` on `postgres` entities
  - Non-empty `schema_path` if specified in `secrets`
  """

  use Spark.Dsl.Verifier

  alias AshInfra.Stack.Entities.{App, Bucket, Email, Postgres, Secret}
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @env_var_regex ~r/^[A-Z][A-Z0-9_]*$/

  @impl true
  def verify(dsl_state) do
    module = Verifier.get_persisted(dsl_state, :module)
    entities = Verifier.get_entities(dsl_state, [:capabilities])

    with :ok <- check_duplicates(module, entities),
         :ok <- validate_entities(module, entities) do
      validate_secrets_section(module, dsl_state)
    end
  end

  defp check_duplicates(module, entities) do
    entities
    |> Enum.group_by(&entity_kind/1)
    |> Enum.reduce_while(:ok, fn {kind, items}, :ok ->
      case find_duplicate_name(items) do
        nil ->
          {:cont, :ok}

        dup_name ->
          {:halt,
           {:error,
            DslError.exception(
              module: module,
              path: [kind, dup_name],
              message:
                "Duplicate #{kind} capability #{inspect(dup_name)} declared in #{inspect(module)}"
            )}}
      end
    end)
  end

  defp validate_entities(module, entities) do
    Enum.reduce_while(entities, :ok, fn entity, :ok ->
      case validate_entity(module, entity) do
        :ok -> {:cont, :ok}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp validate_entity(module, %App{name: name, port_env: port_env}) do
    validate_env_name(module, [:app, name, :port_env], port_env)
  end

  defp validate_entity(module, %Postgres{
         name: name,
         version: version,
         database_url_env: database_url_env
       }) do
    cond do
      not is_binary(version) or String.trim(version) == "" ->
        {:error,
         DslError.exception(
           module: module,
           path: [:postgres, name, :version],
           message: "Postgres version must be a non-empty string, got: #{inspect(version)}"
         )}

      true ->
        validate_env_name(module, [:postgres, name, :database_url_env], database_url_env)
    end
  end

  defp validate_entity(module, %Email{name: name, domain: domain}) do
    if is_binary(domain) and String.trim(domain) != "" and String.contains?(domain, ".") do
      :ok
    else
      {:error,
       DslError.exception(
         module: module,
         path: [:email, name, :domain],
         message: "Email domain must be a valid domain name, got: #{inspect(domain)}"
       )}
    end
  end

  defp validate_entity(module, %Secret{name: name, env: env}) do
    validate_env_name(module, [:secret, name, :env], env)
  end

  defp validate_entity(_module, %Bucket{}), do: :ok

  defp validate_secrets_section(module, dsl_state) do
    schema_path = Verifier.get_option(dsl_state, [:secrets], :schema_path)

    cond do
      is_nil(schema_path) ->
        :ok

      is_binary(schema_path) and String.trim(schema_path) != "" ->
        :ok

      true ->
        {:error,
         DslError.exception(
           module: module,
           path: [:secrets, :schema_path],
           message: "secrets schema_path must be a non-empty string"
         )}
    end
  end

  defp validate_env_name(module, path, env) do
    if is_binary(env) and Regex.match?(@env_var_regex, env) do
      :ok
    else
      {:error,
       DslError.exception(
         module: module,
         path: path,
         message: "Environment variable name must match ^[A-Z][A-Z0-9_]*$, got: #{inspect(env)}"
       )}
    end
  end

  defp find_duplicate_name(items) do
    items
    |> Enum.reduce_while(MapSet.new(), fn item, seen ->
      if MapSet.member?(seen, item.name) do
        {:halt, {:dup, item.name}}
      else
        {:cont, MapSet.put(seen, item.name)}
      end
    end)
    |> case do
      {:dup, name} -> name
      _ -> nil
    end
  end

  defp entity_kind(%App{}), do: :app
  defp entity_kind(%Postgres{}), do: :postgres
  defp entity_kind(%Bucket{}), do: :bucket
  defp entity_kind(%Email{}), do: :email
  defp entity_kind(%Secret{}), do: :secret
end
