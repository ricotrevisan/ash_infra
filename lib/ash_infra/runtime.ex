defmodule AshInfra.Runtime do
  @moduledoc """
  Runtime capability lookup for `AshInfra.Stack` modules.

  All concrete bindings (bucket adapters, email adapters, secret fetchers) are
  resolved purely at runtime via `:ash_infra` application config (populated by
  `AshInfra.ConfigProvider` or `config/runtime.exs`), allowing a single compiled
  release to promote across `:preview`, `:staging`, and `:prod`.
  """

  alias AshInfra.{Bucket, Email, Requirement, SecretError, Spec}
  alias AshInfra.Stack.Info

  @doc """
  Returns the runtime configuration keyword list or map for `stack_module`.
  """
  @spec stack_config(module()) :: keyword() | map()
  def stack_config(stack_module) when is_atom(stack_module) do
    Application.get_env(:ash_infra, stack_module) ||
      get_in(Application.get_env(:ash_infra, :stacks, %{}), [stack_module]) ||
      []
  end

  @doc """
  Resolves a runtime `%AshInfra.Bucket.Handle{}` for `bucket_name` declared in `stack_module`.
  """
  @spec bucket(module(), atom()) :: Bucket.Handle.t()
  def bucket(stack_module, bucket_name) when is_atom(stack_module) and is_atom(bucket_name) do
    ensure_declared!(stack_module, :bucket, bucket_name)

    cfg = stack_config(stack_module)
    buckets_cfg = fetch_key(cfg, :buckets) || %{}

    case fetch_key(buckets_cfg, bucket_name) do
      nil ->
        raise ArgumentError,
              "No runtime bucket binding configured for #{inspect(bucket_name)} on #{inspect(stack_module)}. " <>
                "Configure `config :ash_infra, #{inspect(stack_module)}, buckets: %{#{bucket_name}: {Adapter, opts}}` or use AshInfra.ConfigProvider."

      binding ->
        {adapter, adapter_cfg} = normalize_binding(binding, %{name: bucket_name})

        %Bucket.Handle{
          stack: stack_module,
          name: bucket_name,
          adapter: adapter,
          config: adapter_cfg
        }
    end
  end

  @doc """
  Resolves a runtime `%AshInfra.Email.Handle{}` for `email_name` declared in `stack_module`.
  """
  @spec email(module(), atom()) :: Email.Handle.t()
  def email(stack_module, email_name) when is_atom(stack_module) and is_atom(email_name) do
    ensure_declared!(stack_module, :email, email_name)

    cfg = stack_config(stack_module)
    emails_cfg = fetch_key(cfg, :emails) || %{}

    case fetch_key(emails_cfg, email_name) do
      nil ->
        raise ArgumentError,
              "No runtime email binding configured for #{inspect(email_name)} on #{inspect(stack_module)}. " <>
                "Configure `config :ash_infra, #{inspect(stack_module)}, emails: %{#{email_name}: {Adapter, opts}}` or use AshInfra.ConfigProvider."

      binding ->
        email_decl = Enum.find(Info.emails(stack_module), &(&1.name == email_name))

        defaults =
          %{name: email_name}
          |> maybe_put(:domain, email_decl && email_decl.domain)
          |> maybe_put(:from, email_decl && email_decl.from)

        {adapter, adapter_cfg} = normalize_binding(binding, defaults)

        %Email.Handle{
          stack: stack_module,
          name: email_name,
          adapter: adapter,
          config: adapter_cfg
        }
    end
  end

  @doc """
  Resolves a secret value at runtime without ever logging or returning its value in errors.

  Returns `{:ok, value}` or `{:error, %AshInfra.SecretError{}}`.
  """
  @spec secret(module(), atom(), keyword()) :: {:ok, String.t()} | {:error, SecretError.t()}
  def secret(stack_module, secret_name, opts \\ [])
      when is_atom(stack_module) and is_atom(secret_name) do
    spec = Keyword.get_lazy(opts, :spec, fn -> Spec.build(stack_module) end)

    case Spec.get(spec, :secret, secret_name) do
      nil ->
        {:error,
         SecretError.exception(
           stack: stack_module,
           name: secret_name,
           message:
             "Undeclared secret #{inspect(secret_name)} requested from #{inspect(stack_module)}"
         )}

      %Requirement{attributes: attrs, sources: sources} ->
        env_name = Map.get(attrs, :env) || secret_name |> Atom.to_string() |> String.upcase()
        env_fetcher = resolve_env_fetcher(stack_module, opts)

        case env_fetcher.(env_name) do
          val when is_binary(val) and byte_size(val) > 0 ->
            {:ok, val}

          _ ->
            {:error,
             SecretError.exception(
               stack: stack_module,
               name: secret_name,
               env: env_name,
               sources: sources
             )}
        end
    end
  end

  @doc """
  Resolves a secret value at runtime or raises `AshInfra.SecretError` with Ash provenance.
  Never prints or embeds secret values in error messages.
  """
  @spec secret!(module(), atom(), keyword()) :: String.t()
  def secret!(stack_module, secret_name, opts \\ []) do
    case secret(stack_module, secret_name, opts) do
      {:ok, value} -> value
      {:error, %SecretError{} = error} -> raise error
    end
  end

  @doc false
  def normalize_binding({adapter, config}, defaults) when is_atom(adapter) do
    cfg_map = if is_list(config), do: Map.new(config), else: Map.new(config || %{})
    {adapter, Map.merge(defaults, cfg_map)}
  end

  def normalize_binding(adapter, defaults) when is_atom(adapter) do
    {adapter, defaults}
  end

  def normalize_binding(opts, defaults) when is_list(opts) do
    case Keyword.pop(opts, :adapter) do
      {nil, _} ->
        raise ArgumentError,
              "Runtime binding keyword list must include :adapter, got: #{inspect(opts)}"

      {adapter, rest} ->
        {adapter, Map.merge(defaults, Map.new(rest))}
    end
  end

  def normalize_binding(%{adapter: adapter} = map, defaults) do
    {adapter, Map.merge(defaults, Map.delete(map, :adapter))}
  end

  defp ensure_declared!(stack_module, :bucket, name) do
    if Info.stack?(stack_module) do
      declared = Enum.any?(Info.buckets(stack_module), &(&1.name == name))

      unless declared do
        raise ArgumentError,
              "Bucket #{inspect(name)} is not declared in #{inspect(stack_module)}"
      end
    end
  end

  defp ensure_declared!(stack_module, :email, name) do
    if Info.stack?(stack_module) do
      declared = Enum.any?(Info.emails(stack_module), &(&1.name == name))

      unless declared do
        raise ArgumentError,
              "Email #{inspect(name)} is not declared in #{inspect(stack_module)}"
      end
    end
  end

  defp resolve_env_fetcher(stack_module, opts) do
    case Keyword.get(opts, :env_fetcher) do
      fun when is_function(fun, 1) ->
        fun

      _ ->
        cfg = stack_config(stack_module)

        case fetch_key(cfg, :secret_fetcher) || fetch_key(cfg, :env_fetcher) do
          fun when is_function(fun, 1) -> fun
          _ -> &System.get_env/1
        end
    end
  end

  defp fetch_key(map, key) when is_map(map), do: Map.get(map, key)
  defp fetch_key(kw, key) when is_list(kw), do: Keyword.get(kw, key)
  defp fetch_key(_, _), do: nil

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)
end
