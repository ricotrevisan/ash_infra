defmodule AshInfra.Bucket.S3Config do
  @moduledoc """
  Runtime S3 / Cloudflare R2 / RustFS configuration adapter for `AshInfra.Bucket`.

  Resolves bucket name, endpoint, region, and credentials from environment variables
  at runtime without pulling in a heavy AWS SDK dependency in v0.1.

  Secret keys are excluded from `Inspect` output so credentials never leak into logs.
  """

  @behaviour AshInfra.Bucket

  @derive {Inspect, except: [:secret_access_key]}
  defstruct [
    :bucket,
    :endpoint,
    :region,
    :access_key_id,
    :secret_access_key,
    :prefix,
    public: false,
    force_path_style: false
  ]

  @type t :: %__MODULE__{
          bucket: String.t() | nil,
          endpoint: String.t() | nil,
          region: String.t() | nil,
          access_key_id: String.t() | nil,
          secret_access_key: String.t() | nil,
          prefix: String.t() | nil,
          public: boolean(),
          force_path_style: boolean()
        }

  @doc """
  Resolves a runtime `%AshInfra.Bucket.S3Config{}` struct from adapter config
  and environment variables.

  ## Config Keys

  - `:bucket` or `:bucket_env` (required)
  - `:endpoint` or `:endpoint_env` (default env `"S3_ENDPOINT"`)
  - `:region` or `:region_env` (default env `"S3_REGION"`, fallback `"auto"`)
  - `:access_key_id_env` (default `"S3_ACCESS_KEY_ID"`)
  - `:secret_access_key_env` (default `"S3_SECRET_ACCESS_KEY"`)
  - `:force_path_style` (boolean, default `false`)
  - `:public` (boolean, default `false`)
  - `:prefix` (optional key prefix)
  """
  @spec resolve(map() | keyword(), keyword()) :: {:ok, t()} | {:error, String.t()}
  def resolve(config, opts \\ []) do
    cfg = normalize(config)
    env_fetcher = resolve_env_fetcher(cfg, opts)

    bucket = fetch_value(cfg, :bucket, :bucket_env, nil, env_fetcher)
    endpoint = fetch_value(cfg, :endpoint, :endpoint_env, "S3_ENDPOINT", env_fetcher)
    region = fetch_value(cfg, :region, :region_env, "S3_REGION", env_fetcher) || "auto"

    access_key_id =
      fetch_value(cfg, :access_key_id, :access_key_id_env, "S3_ACCESS_KEY_ID", env_fetcher)

    secret_access_key =
      fetch_value(
        cfg,
        :secret_access_key,
        :secret_access_key_env,
        "S3_SECRET_ACCESS_KEY",
        env_fetcher
      )

    if is_binary(bucket) and String.trim(bucket) != "" do
      {:ok,
       %__MODULE__{
         bucket: bucket,
         endpoint: endpoint,
         region: region,
         access_key_id: access_key_id,
         secret_access_key: secret_access_key,
         prefix: Map.get(cfg, :prefix),
         public: Map.get(cfg, :public, false),
         force_path_style: Map.get(cfg, :force_path_style, false)
       }}
    else
      bucket_env = Map.get(cfg, :bucket_env)

      hint =
        if bucket_env,
          do: " (missing env #{inspect(bucket_env)})",
          else: ""

      {:error, "S3Config bucket name is not configured#{hint}"}
    end
  end

  @impl true
  def validate_config(config, opts) do
    cfg = normalize(config)
    env_fetcher = resolve_env_fetcher(cfg, opts)
    require_credentials = Map.get(cfg, :require_credentials, false)

    with {:ok, resolved} <- resolve(cfg, env_fetcher: env_fetcher) do
      cond do
        require_credentials and blank?(resolved.access_key_id) ->
          env = Map.get(cfg, :access_key_id_env, "S3_ACCESS_KEY_ID")
          {:error, "Missing S3 access key id from environment variable #{inspect(env)}"}

        require_credentials and blank?(resolved.secret_access_key) ->
          env = Map.get(cfg, :secret_access_key_env, "S3_SECRET_ACCESS_KEY")
          {:error, "Missing S3 secret access key from environment variable #{inspect(env)}"}

        true ->
          :ok
      end
    end
  end

  defp resolve_env_fetcher(cfg, opts) do
    case Keyword.get(opts, :env_fetcher) || Map.get(cfg, :env_fetcher) do
      fun when is_function(fun, 1) -> fun
      _ -> &System.get_env/1
    end
  end

  @impl true
  def put(config, key, data, opts) do
    delegate_transport(config, :put, [key, IO.iodata_to_binary(data), opts])
  end

  @impl true
  def get(config, key) do
    delegate_transport(config, :get, [key])
  end

  @impl true
  def delete(config, key) do
    delegate_transport(config, :delete, [key])
  end

  @impl true
  def list(config, opts) do
    delegate_transport(config, :list, [opts])
  end

  defp delegate_transport(config, op, args) do
    cfg = normalize(config)

    with {:ok, resolved} <- resolve(cfg) do
      case Map.get(cfg, :transport) do
        fun when is_function(fun, 3) ->
          fun.(resolved, op, args)

        nil ->
          {:error, {:s3_transport_not_configured, resolved}}
      end
    end
  end

  defp fetch_value(cfg, direct_key, env_key, default_env, env_fetcher) do
    case Map.get(cfg, direct_key) do
      val when is_binary(val) and byte_size(val) > 0 ->
        val

      _ ->
        env_name = Map.get(cfg, env_key, default_env)

        if is_binary(env_name) do
          case env_fetcher.(env_name) do
            val when is_binary(val) and byte_size(val) > 0 -> val
            _ -> nil
          end
        else
          nil
        end
    end
  end

  defp blank?(nil), do: true
  defp blank?(str) when is_binary(str), do: String.trim(str) == ""

  defp normalize(config) when is_map(config), do: config
  defp normalize(config) when is_list(config), do: Map.new(config)
end
