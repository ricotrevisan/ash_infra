defmodule AshInfra.Consumers.Local do
  @moduledoc """
  Local / Worktree / CI environment consumer for `AshInfra.Spec`.

  Consumes an `AshInfra.Spec` plus a namespace slug (such as a git worktree name
  or CI job + `MIX_TEST_PARTITION`) to generate isolated environment variables:
  - Collision-resistant PostgreSQL database names & `DATABASE_URL`
  - Isolated S3 / RustFS bucket names & `ASH_INFRA_BUCKET_*` env vars
  - Deterministic default HTTP port offset (`PORT`, `PHX_HOST`, `PHX_URL_SCHEME`, `PHX_URL_PORT`),
    overridable via explicit `:port`
  - Stage and namespace metadata (`ASH_INFRA_STAGE`, `ASH_INFRA_NAMESPACE`)

  Solves shared-Postgres and shared-RustFS/S3 parallel worktrees and partitioned CI runs.
  """

  alias AshInfra.{Requirement, Spec}

  defmodule Env do
    @moduledoc "Generated isolated local/worktree/CI environment specification."

    @type t :: %__MODULE__{
            namespace: String.t(),
            slug: String.t(),
            port: pos_integer(),
            stage: String.t(),
            databases: %{optional(atom()) => String.t()},
            buckets: %{optional(atom()) => String.t()},
            vars: [{String.t(), String.t()}]
          }

    defstruct [:namespace, :slug, :port, :stage, databases: %{}, buckets: %{}, vars: []]
  end

  @default_port_base 4100
  @default_port_span 1800

  @doc """
  Generates an isolated `%AshInfra.Consumers.Local.Env{}` for `spec_or_stack`.

  ## Options

  - `:namespace` (required) - worktree or CI slug (e.g. `"wt-billing"`, `"ci-main"`)
  - `:partition` - optional partition suffix (e.g. `MIX_TEST_PARTITION` value `"1"`, `"2"`)
  - `:stage` - override `ASH_INFRA_STAGE` (defaults to `"test"` if `:partition` given, else `"dev"`)
  - `:pg_host` - default `"127.0.0.1"`
  - `:pg_port` - default `5432`
  - `:pg_user` - default `"postgres"`
  - `:pg_password` - default `"postgres"`
  - `:s3_endpoint` - default `"http://127.0.0.1:9000"`
  - `:s3_region` - default `"us-east-1"`
  - `:domain_suffix` - default `"localhost"`
  - `:port` - explicit HTTP port override (`1..65535`); defaults to a deterministic hash offset
  - `:port_base` - default `4100`
  - `:port_span` - default `1800`
  """
  @spec generate(Spec.t() | module(), keyword()) :: Env.t()
  def generate(spec_or_stack, opts) when is_list(opts) do
    spec =
      case spec_or_stack do
        %Spec{} = s -> s
        mod when is_atom(mod) -> Spec.build(mod)
      end

    raw_ns = Keyword.fetch!(opts, :namespace)
    partition = normalize_partition(Keyword.get(opts, :partition))

    full_namespace =
      case partition do
        nil -> to_string(raw_ns)
        part -> "#{raw_ns}-p#{part}"
      end

    slug = slugify(full_namespace)
    pg_slug = String.replace(slug, "-", "_")
    hash_suffix = short_hash(full_namespace)

    app_name = if spec.app, do: Atom.to_string(spec.app), else: "app"
    app_slug = slugify(app_name)
    app_pg = String.replace(app_slug, "-", "_")

    stage =
      Keyword.get(opts, :stage) ||
        if partition, do: "test", else: "dev"

    port = resolve_port(spec.stack, full_namespace, opts)

    domain_suffix = Keyword.get(opts, :domain_suffix, "localhost")
    host = "#{slug}.#{domain_suffix}"

    primary_http = List.first(spec.http)
    https? = if primary_http, do: Map.get(primary_http.attributes, :https, true), else: true

    port_env =
      if primary_http, do: Map.get(primary_http.attributes, :port_env, "PORT"), else: "PORT"

    pg_host = Keyword.get(opts, :pg_host, "127.0.0.1")
    pg_port = Keyword.get(opts, :pg_port, 5432)
    pg_user = Keyword.get(opts, :pg_user, "postgres")
    pg_password = Keyword.get(opts, :pg_password, "postgres")

    {databases, pg_vars} =
      build_postgres_vars(
        spec.postgres,
        app_pg,
        pg_slug,
        hash_suffix,
        pg_user,
        pg_password,
        pg_host,
        pg_port
      )

    s3_endpoint = Keyword.get(opts, :s3_endpoint, "http://127.0.0.1:9000")
    s3_region = Keyword.get(opts, :s3_region, "us-east-1")

    {buckets, bucket_vars} =
      build_bucket_vars(spec.buckets, app_slug, slug, hash_suffix, s3_endpoint, s3_region)

    http_vars = [
      {"ASH_INFRA_NAMESPACE", "#{slug}-#{hash_suffix}"},
      {"ASH_INFRA_STAGE", to_string(stage)},
      {port_env, Integer.to_string(port)},
      {"PHX_HOST", host},
      {"PHX_URL_SCHEME", if(https?, do: "https", else: "http")},
      {"PHX_URL_PORT", if(https?, do: "443", else: Integer.to_string(port))}
    ]

    vars =
      (http_vars ++ pg_vars ++ bucket_vars)
      |> Enum.uniq_by(&elem(&1, 0))
      |> Enum.sort_by(&elem(&1, 0))

    %Env{
      namespace: full_namespace,
      slug: "#{slug}-#{hash_suffix}",
      port: port,
      stage: to_string(stage),
      databases: databases,
      buckets: buckets,
      vars: vars
    }
  end

  @doc """
  Formats generated environment variables as POSIX shell `export` lines.
  """
  @spec format_shell(Env.t()) :: String.t()
  def format_shell(%Env{vars: vars}) do
    vars
    |> Enum.map_join("\n", fn {k, v} ->
      escaped = String.replace(v, "\"", "\\\"")
      "export #{k}=\"#{escaped}\""
    end)
    |> Kernel.<>("\n")
  end

  @doc """
  Formats generated environment variables as `.env` `KEY=VALUE` lines.
  """
  @spec format_dotenv(Env.t()) :: String.t()
  def format_dotenv(%Env{vars: vars}) do
    vars
    |> Enum.map_join("\n", fn {k, v} -> "#{k}=#{v}" end)
    |> Kernel.<>("\n")
  end

  defp build_postgres_vars(pg_reqs, app_pg, pg_slug, hash_suffix, user, password, host, port) do
    Enum.reduce(pg_reqs, {%{}, []}, fn %Requirement{name: name, attributes: attrs},
                                       {db_map, vars} ->
      name_pg = name |> Atom.to_string() |> slugify() |> String.replace("-", "_")
      db_name = truncate_ident("#{app_pg}_#{name_pg}_#{pg_slug}", hash_suffix, "_", 63)
      url_env = Map.get(attrs, :database_url_env, "DATABASE_URL")
      db_url = "postgres://#{user}:#{password}@#{host}:#{port}/#{db_name}"
      upper = name |> Atom.to_string() |> String.upcase()

      new_vars = [
        {url_env, db_url},
        {"ASH_INFRA_DB_#{upper}_NAME", db_name}
      ]

      {Map.put(db_map, name, db_name), vars ++ new_vars}
    end)
  end

  defp build_bucket_vars([], _app_slug, _slug, _hash_suffix, _endpoint, _region), do: {%{}, []}

  defp build_bucket_vars(bucket_reqs, app_slug, slug, hash_suffix, endpoint, region) do
    {buckets, per_bucket_vars} =
      Enum.reduce(bucket_reqs, {%{}, []}, fn %Requirement{name: name}, {b_map, vars} ->
        name_slug = name |> Atom.to_string() |> slugify()
        bucket_name = truncate_ident("#{app_slug}-#{slug}-#{name_slug}", hash_suffix, "-", 63)
        upper = name |> Atom.to_string() |> String.upcase()

        {
          Map.put(b_map, name, bucket_name),
          vars ++ [{"ASH_INFRA_BUCKET_#{upper}", bucket_name}]
        }
      end)

    shared_vars = [
      {"S3_ENDPOINT", endpoint},
      {"S3_REGION", region},
      {"S3_FORCE_PATH_STYLE", "true"}
    ]

    {buckets, shared_vars ++ per_bucket_vars}
  end

  defp slugify(str) do
    str
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
    |> case do
      "" -> "ns"
      clean -> clean
    end
  end

  defp short_hash(str) do
    :crypto.hash(:sha256, str)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 6)
  end

  defp truncate_ident(prefix, hash_suffix, sep, max_len) do
    suffix = sep <> hash_suffix
    max_prefix = max_len - byte_size(suffix)

    trimmed =
      prefix
      |> String.slice(0, max(max_prefix, 1))
      |> String.trim_trailing(sep)

    trimmed <> suffix
  end

  defp resolve_port(stack, full_namespace, opts) do
    case Keyword.get(opts, :port) do
      nil ->
        port_base = Keyword.get(opts, :port_base, @default_port_base)
        port_span = Keyword.get(opts, :port_span, @default_port_span)
        port_base + :erlang.phash2({stack, full_namespace}, port_span)

      port when is_integer(port) and port >= 1 and port <= 65_535 ->
        port

      invalid ->
        raise ArgumentError, "Invalid :port #{inspect(invalid)}; expected an integer in 1..65535"
    end
  end

  defp normalize_partition(nil), do: nil
  defp normalize_partition(""), do: nil
  defp normalize_partition(part), do: to_string(part)
end
