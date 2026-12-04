defmodule AshInfra.ConfigProvider do
  @moduledoc """
  `Config.Provider` implementation for build-once, promote-everywhere OTP releases.

  Loads runtime capability bindings for one or more `AshInfra.Stack` modules at
  release boot time based on `stage` (`"preview"`, `"staging"`, `"prod"`, `"dev"`, `"test"`)
  and runtime environment variables — without baking provider choices into `MIX_ENV`.

  ## Release Configuration (`mix.exs`)

      releases: [
        my_app: [
          config_providers: [
            {AshInfra.ConfigProvider,
              stack: MyApp.Infra,
              stage_env: "ASH_INFRA_STAGE",
              default_stage: "prod"}
          ]
        ]
      ]

  ## Stage Conventions

  - `"test"` -> `AshInfra.Bucket.Memory` + `AshInfra.Email.Memory`
  - `"dev"` -> `AshInfra.Bucket.LocalFS` (or `AshInfra.Bucket.S3Config` if `S3_ENDPOINT` is set)
    + `AshInfra.Email.LocalLog`
  - `"preview"` / `"staging"` / `"prod"` -> `AshInfra.Bucket.S3Config` + `AshInfra.Email.CloudflareHTTPS`
    configured via runtime environment variables (never storing secret values in config).
  """

  @behaviour Config.Provider

  alias AshInfra.Spec

  @valid_stages ~w(test dev preview staging prod)

  @impl true
  def init(opts) when is_list(opts) do
    stacks =
      cond do
        Keyword.has_key?(opts, :stacks) -> List.wrap(Keyword.fetch!(opts, :stacks))
        Keyword.has_key?(opts, :stack) -> [Keyword.fetch!(opts, :stack)]
        true -> raise ArgumentError, "AshInfra.ConfigProvider requires :stack or :stacks option"
      end

    opts
    |> Keyword.put(:stacks, stacks)
    |> Keyword.put_new(:stage_env, "ASH_INFRA_STAGE")
    |> Keyword.put_new(:default_stage, "prod")
    |> Keyword.put_new(:local_fs_root, Path.join(["tmp", "ash_infra", "buckets"]))
  end

  @impl true
  def load(config, opts) do
    env_fetcher = Keyword.get(opts, :env_fetcher, &System.get_env/1)
    stage = resolve_stage(opts, env_fetcher)
    stacks = Keyword.fetch!(opts, :stacks)
    existing_ash_infra = Keyword.get(config, :ash_infra, [])

    stack_entries =
      Enum.map(stacks, fn stack_mod ->
        spec = Spec.build(stack_mod)
        defaults = build_stack_runtime_config(spec, stage, opts, env_fetcher)
        nested = fetch_nested_stack_config(existing_ash_infra, stack_mod)
        direct = Keyword.get(existing_ash_infra, stack_mod)

        merged =
          defaults
          |> merge_stack_config(nested)
          |> merge_stack_config(direct)

        {stack_mod, merged}
      end)

    Config.Reader.merge(config, ash_infra: stack_entries)
  end

  defp fetch_nested_stack_config(existing_ash_infra, stack_mod) do
    case Keyword.get(existing_ash_infra, :stacks) do
      stacks when is_map(stacks) -> Map.get(stacks, stack_mod)
      stacks when is_list(stacks) -> Keyword.get(stacks, stack_mod)
      _ -> nil
    end
  end

  defp merge_stack_config(defaults, nil), do: defaults

  defp merge_stack_config(defaults, existing) do
    existing_kw = normalize_kw(existing)

    merged_buckets =
      merge_capability_bindings(
        Keyword.get(defaults, :buckets, %{}),
        Keyword.get(existing_kw, :buckets, %{})
      )

    merged_emails =
      merge_capability_bindings(
        Keyword.get(defaults, :emails, %{}),
        Keyword.get(existing_kw, :emails, %{})
      )

    defaults
    |> Keyword.merge(existing_kw)
    |> Keyword.put(:buckets, merged_buckets)
    |> Keyword.put(:emails, merged_emails)
  end

  defp merge_capability_bindings(default_map, existing_bindings) do
    existing_map = normalize_map(existing_bindings)

    Map.merge(default_map, existing_map, fn _name, default_binding, existing_binding ->
      merge_single_binding(default_binding, existing_binding)
    end)
  end

  defp merge_single_binding(default_binding, existing_binding) do
    {default_adapter, default_opts} = unpack_binding(default_binding)
    {existing_adapter, existing_opts} = unpack_binding(existing_binding)

    cond do
      is_nil(existing_adapter) ->
        {default_adapter, Map.merge(default_opts, existing_opts)}

      existing_adapter == default_adapter ->
        {existing_adapter, Map.merge(default_opts, existing_opts)}

      true ->
        {existing_adapter, existing_opts}
    end
  end

  defp unpack_binding({adapter, cfg}) when is_atom(adapter),
    do: {adapter, normalize_map(cfg)}

  defp unpack_binding(adapter) when is_atom(adapter),
    do: {adapter, %{}}

  defp unpack_binding(opts) when is_list(opts) do
    {adapter, rest} = Keyword.pop(opts, :adapter)
    {adapter, normalize_map(rest)}
  end

  defp unpack_binding(map) when is_map(map) do
    {adapter, rest} = Map.pop(map, :adapter)
    {adapter, rest}
  end

  defp normalize_kw(kw) when is_list(kw), do: kw
  defp normalize_kw(map) when is_map(map), do: Map.to_list(map)

  defp normalize_map(nil), do: %{}
  defp normalize_map(map) when is_map(map), do: map
  defp normalize_map(kw) when is_list(kw), do: Map.new(kw)

  @doc """
  Computes the runtime configuration keyword list for a single `AshInfra.Spec` and `stage`.
  """
  @spec build_stack_runtime_config(Spec.t(), String.t(), keyword(), (String.t() ->
                                                                       String.t() | nil)) ::
          keyword()
  def build_stack_runtime_config(%Spec{} = spec, stage, opts, env_fetcher) do
    buckets =
      Map.new(spec.buckets, fn req ->
        {req.name, bucket_binding(spec, req, stage, opts, env_fetcher)}
      end)

    emails =
      Map.new(spec.emails, fn req ->
        {req.name, email_binding(req, stage, env_fetcher)}
      end)

    [
      stage: String.to_atom(stage),
      buckets: buckets,
      emails: emails
    ]
  end

  defp resolve_stage(opts, env_fetcher) do
    raw =
      case Keyword.get(opts, :stage) do
        nil ->
          stage_env = Keyword.fetch!(opts, :stage_env)
          env_fetcher.(stage_env) || Keyword.fetch!(opts, :default_stage)

        explicit when is_atom(explicit) ->
          Atom.to_string(explicit)

        explicit when is_binary(explicit) ->
          explicit
      end

    normalized = raw |> String.trim() |> String.downcase()

    if normalized in @valid_stages do
      normalized
    else
      raise ArgumentError,
            "Invalid AshInfra stage #{inspect(raw)}; expected one of #{inspect(@valid_stages)}"
    end
  end

  defp bucket_binding(_spec, req, "test", _opts, _env_fetcher) do
    {AshInfra.Bucket.Memory, %{name: req.name}}
  end

  defp bucket_binding(spec, req, "dev", opts, env_fetcher) do
    s3_endpoint = env_fetcher.("S3_ENDPOINT")

    if is_binary(s3_endpoint) and String.trim(s3_endpoint) != "" do
      s3_bucket_binding(spec, req, "dev", env_fetcher, force_path_style: true)
    else
      root = Path.join(Keyword.fetch!(opts, :local_fs_root), Atom.to_string(req.name))
      {AshInfra.Bucket.LocalFS, %{root: root, name: req.name}}
    end
  end

  defp bucket_binding(spec, req, stage, _opts, env_fetcher)
       when stage in ["preview", "staging", "prod"] do
    s3_bucket_binding(spec, req, stage, env_fetcher, force_path_style: false)
  end

  defp s3_bucket_binding(spec, req, stage, env_fetcher, extra_opts) do
    bucket_env = bucket_env_name(req.name)
    app_prefix = if spec.app, do: Atom.to_string(spec.app), else: "app"
    namespace = env_fetcher.("ASH_INFRA_NAMESPACE")

    default_bucket_name =
      case namespace do
        ns when is_binary(ns) and ns != "" -> "#{app_prefix}-#{ns}-#{req.name}"
        _ -> "#{app_prefix}-#{stage}-#{req.name}"
      end

    resolved_bucket = env_fetcher.(bucket_env) || default_bucket_name

    cfg =
      %{
        name: req.name,
        bucket: resolved_bucket,
        bucket_env: bucket_env,
        endpoint_env: "S3_ENDPOINT",
        region_env: "S3_REGION",
        access_key_id_env: "S3_ACCESS_KEY_ID",
        secret_access_key_env: "S3_SECRET_ACCESS_KEY",
        public: Map.get(req.attributes, :public, false),
        force_path_style: Keyword.get(extra_opts, :force_path_style, false)
      }
      |> maybe_put(:prefix, namespace && "#{namespace}/")

    {AshInfra.Bucket.S3Config, cfg}
  end

  defp email_binding(req, "test", _env_fetcher) do
    {AshInfra.Email.Memory,
     %{
       name: req.name,
       domain: Map.get(req.attributes, :domain),
       from: Map.get(req.attributes, :from)
     }}
  end

  defp email_binding(req, "dev", _env_fetcher) do
    {AshInfra.Email.LocalLog,
     %{
       name: req.name,
       domain: Map.get(req.attributes, :domain),
       from: Map.get(req.attributes, :from)
     }}
  end

  defp email_binding(req, stage, env_fetcher) when stage in ["preview", "staging", "prod"] do
    domain = env_fetcher.("EMAIL_DOMAIN") || Map.get(req.attributes, :domain)

    {AshInfra.Email.CloudflareHTTPS,
     %{
       name: req.name,
       domain: domain,
       from: Map.get(req.attributes, :from),
       account_id_env: "CLOUDFLARE_ACCOUNT_ID",
       api_token_env: "CLOUDFLARE_API_TOKEN",
       domain_env: "EMAIL_DOMAIN"
     }}
  end

  defp bucket_env_name(name) do
    "ASH_INFRA_BUCKET_" <> (name |> Atom.to_string() |> String.upcase())
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)
end
