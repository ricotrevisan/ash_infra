defmodule AshInfra.Verifier do
  @moduledoc """
  Cross-module contract verifier for `AshInfra.Stack` and its inspected Ash resources.

  Checks:
  1. Every capability referenced by an Ash resource (`uses_bucket`, `uses_email`, `uses_secret`)
     is explicitly declared in the stack.
  2. If `secrets.schema_path` (e.g. `.env.schema` for `varlock`) is configured, the file exists
     and declares every required secret's environment variable key.
  3. No secret values or forbidden secret-value keys leak into the derived `AshInfra.Spec`.
  """

  alias AshInfra.{EnvSchema, Error, Provenance, Requirement, Spec, VerificationError}
  alias AshInfra.Resource.Info, as: ResourceInfo
  alias AshInfra.Stack.Info, as: StackInfo

  @forbidden_attr_keys MapSet.new([
                         :value,
                         "value",
                         :secret_value,
                         "secret_value",
                         :password,
                         "password",
                         :token,
                         "token",
                         :api_key,
                         "api_key"
                       ])

  @doc """
  Verifies `stack_module` and returns `:ok` or `{:error, [%AshInfra.Error{}]}`.

  ## Options

  - `:schema_path` - override the stack's `secrets.schema_path` (set to `false` to skip)
  - `:intents` - extra `AshInfra.Intent` modules forwarded to `AshInfra.Spec.build/2`
  - `:extra_resources` - extra resources forwarded to `AshInfra.Spec.build/2`
  - `:forbidden_values` - list of sentinel secret strings that must never appear in the spec
  """
  @spec verify(module(), keyword()) :: :ok | {:error, [Error.t()]}
  def verify(stack_module, opts \\ []) when is_atom(stack_module) do
    spec = Spec.build(stack_module, Keyword.take(opts, [:intents, :extra_resources]))

    errors =
      verify_resource_capabilities(stack_module, spec) ++
        verify_env_schema(stack_module, spec, opts) ++
        verify_no_secret_leaks(stack_module, spec, opts)

    case errors do
      [] -> :ok
      list -> {:error, list}
    end
  end

  @doc """
  Same as `verify/2`, but raises `AshInfra.VerificationError` on failure.
  """
  @spec verify!(module(), keyword()) :: :ok
  def verify!(stack_module, opts \\ []) do
    case verify(stack_module, opts) do
      :ok -> :ok
      {:error, errors} -> raise VerificationError, stack: stack_module, errors: errors
    end
  end

  defp verify_resource_capabilities(stack_module, %Spec{resources: resources}) do
    declared_buckets = stack_module |> StackInfo.buckets() |> MapSet.new(& &1.name)
    declared_emails = stack_module |> StackInfo.emails() |> MapSet.new(& &1.name)

    declared_secrets =
      (Enum.map(StackInfo.secrets(stack_module), & &1.name) ++
         StackInfo.required_secret_names(stack_module))
      |> MapSet.new()

    Enum.flat_map(resources, fn resource ->
      check_buckets(stack_module, resource, declared_buckets) ++
        check_emails(stack_module, resource, declared_emails) ++
        check_secrets(stack_module, resource, declared_secrets)
    end)
  end

  defp check_buckets(stack, resource, declared) do
    resource
    |> ResourceInfo.uses_buckets()
    |> Enum.reject(&MapSet.member?(declared, &1.name))
    |> Enum.map(fn usage ->
      %Error{
        code: :undeclared_bucket,
        kind: :bucket,
        name: usage.name,
        stack: stack,
        resource: resource,
        message:
          "Resource #{inspect(resource)} uses undeclared bucket #{inspect(usage.name)} (declare `bucket #{inspect(usage.name)}` in #{inspect(stack)})",
        sources: [
          Provenance.new(
            resource: resource,
            extension: AshInfra.Resource,
            reason: usage.reason || "uses_bucket #{inspect(usage.name)}"
          )
        ]
      }
    end)
  end

  defp check_emails(stack, resource, declared) do
    resource
    |> ResourceInfo.uses_emails()
    |> Enum.reject(&MapSet.member?(declared, &1.name))
    |> Enum.map(fn usage ->
      %Error{
        code: :undeclared_email,
        kind: :email,
        name: usage.name,
        stack: stack,
        resource: resource,
        message:
          "Resource #{inspect(resource)} uses undeclared email #{inspect(usage.name)} (declare `email #{inspect(usage.name)}` in #{inspect(stack)})",
        sources: [
          Provenance.new(
            resource: resource,
            extension: AshInfra.Resource,
            reason: usage.reason || "uses_email #{inspect(usage.name)}"
          )
        ]
      }
    end)
  end

  defp check_secrets(stack, resource, declared) do
    resource
    |> ResourceInfo.uses_secrets()
    |> Enum.reject(&MapSet.member?(declared, &1.name))
    |> Enum.map(fn usage ->
      %Error{
        code: :undeclared_secret,
        kind: :secret,
        name: usage.name,
        stack: stack,
        resource: resource,
        message:
          "Resource #{inspect(resource)} uses undeclared secret #{inspect(usage.name)} (declare `secret #{inspect(usage.name)}` in #{inspect(stack)})",
        sources: [
          Provenance.new(
            resource: resource,
            extension: AshInfra.Resource,
            reason: usage.reason || "uses_secret #{inspect(usage.name)}"
          )
        ]
      }
    end)
  end

  defp verify_env_schema(stack, %Spec{} = spec, opts) do
    schema_path =
      case Keyword.fetch(opts, :schema_path) do
        {:ok, false} -> nil
        {:ok, path} -> path
        :error -> StackInfo.secrets_schema_path(stack)
      end

    case schema_path do
      nil ->
        []

      path when is_binary(path) ->
        case EnvSchema.parse_file(path) do
          {:error, reason} ->
            [
              %Error{
                code: :missing_env_schema,
                kind: :secret,
                stack: stack,
                message:
                  "Configured secrets schema_path #{inspect(path)} could not be read (#{inspect(reason)})",
                details: %{schema_path: path, reason: reason}
              }
            ]

          {:ok, schema_keys} ->
            spec.secrets
            |> Enum.filter(fn %Requirement{attributes: attrs} ->
              Map.get(attrs, :required, true)
            end)
            |> Enum.flat_map(fn %Requirement{name: name, attributes: attrs, sources: sources} ->
              env_key = Map.get(attrs, :env) || name |> Atom.to_string() |> String.upcase()

              if MapSet.member?(schema_keys, env_key) do
                []
              else
                [
                  %Error{
                    code: :missing_schema_key,
                    kind: :secret,
                    name: name,
                    stack: stack,
                    message:
                      "Required secret #{inspect(name)} (env: #{inspect(env_key)}) is missing from #{inspect(path)}",
                    sources: sources,
                    details: %{env: env_key, schema_path: path}
                  }
                ]
              end
            end)
        end
    end
  end

  defp verify_no_secret_leaks(stack, %Spec{} = spec, opts) do
    forbidden_values =
      opts
      |> Keyword.get(:forbidden_values, [])
      |> Enum.filter(&(is_binary(&1) and byte_size(&1) > 0))

    key_errors =
      spec
      |> Spec.all_requirements()
      |> Enum.flat_map(fn %Requirement{
                            kind: kind,
                            name: name,
                            attributes: attrs,
                            sources: sources
                          } ->
        attrs
        |> Map.keys()
        |> Enum.filter(&MapSet.member?(@forbidden_attr_keys, &1))
        |> Enum.map(fn bad_key ->
          %Error{
            code: :secret_value_leak,
            kind: kind,
            name: name,
            stack: stack,
            message:
              "Requirement #{kind}:#{name} contains forbidden secret-value attribute key #{inspect(bad_key)}",
            sources: sources
          }
        end)
      end)

    value_errors =
      if forbidden_values == [] do
        []
      else
        serialized = inspect(spec)

        Enum.flat_map(forbidden_values, fn sentinel ->
          if String.contains?(serialized, sentinel) do
            [
              %Error{
                code: :secret_value_leak,
                kind: :secret,
                stack: stack,
                message: "A secret value leaked into the derived AshInfra.Spec (value redacted)"
              }
            ]
          else
            []
          end
        end)
      end

    key_errors ++ value_errors
  end
end
