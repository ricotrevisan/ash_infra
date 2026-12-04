defmodule AshInfra.Preflight do
  @moduledoc """
  Boot-time release preflight checker.

  Verifies that the live runtime environment matches every requirement in the
  derived `AshInfra.Spec`, reporting Ash-attributed failure messages (identifying
  which resource/extension required each missing secret, capability, or Postgres
  extension) while **never** printing secret values.
  """

  alias AshInfra.{Bucket, Email, PreflightError, Provenance, Requirement, Runtime, Spec}

  defmodule Failure do
    @moduledoc "A single preflight check failure with Ash provenance."

    @type t :: %__MODULE__{
            kind: atom(),
            name: atom() | String.t(),
            message: String.t(),
            sources: [Provenance.t()]
          }

    @enforce_keys [:kind, :name, :message]
    defstruct [:kind, :name, :message, sources: []]
  end

  @doc """
  Runs all boot-time preflight checks for `stack_module`.

  Returns `:ok` or `{:error, [%AshInfra.Preflight.Failure{}]}`.

  ## Options

  - `:env_fetcher` - `(String.t() -> String.t() | nil)`, defaults to `&System.get_env/1`
  - `:intents` - extra `AshInfra.Intent` modules forwarded to `AshInfra.Spec.build/2`
  - `:extra_resources` - extra resources forwarded to `AshInfra.Spec.build/2`
  - `:db_probe` - optional function `fn %AshInfra.Requirement{} -> :ok | {:ok, %{extensions: [...]}} | {:error, reason} end`
  - `:bucket_probe` - optional function `fn %AshInfra.Requirement{}, %AshInfra.Bucket.Handle{} -> :ok | {:error, reason} end`
  - `:email_probe` - optional function `fn %AshInfra.Requirement{}, %AshInfra.Email.Handle{} -> :ok | {:error, reason} end`
  """
  @spec run(module(), keyword()) :: :ok | {:error, [Failure.t()]}
  def run(stack_module, opts \\ []) when is_atom(stack_module) do
    spec = Spec.build(stack_module, Keyword.take(opts, [:intents, :extra_resources]))
    validate_opts = Keyword.take(opts, [:env_fetcher])

    failures =
      check_secrets(stack_module, spec, opts) ++
        check_buckets(stack_module, spec, validate_opts, Keyword.get(opts, :bucket_probe)) ++
        check_emails(stack_module, spec, validate_opts, Keyword.get(opts, :email_probe)) ++
        check_postgres(spec, Keyword.get(opts, :db_probe))

    case failures do
      [] -> :ok
      list -> {:error, list}
    end
  end

  @doc """
  Same as `run/2`, raising `AshInfra.PreflightError` if any check fails.
  """
  @spec run!(module(), keyword()) :: :ok
  def run!(stack_module, opts \\ []) do
    case run(stack_module, opts) do
      :ok -> :ok
      {:error, failures} -> raise PreflightError, stack: stack_module, failures: failures
    end
  end

  defp check_secrets(stack_module, %Spec{secrets: secrets} = spec, opts) do
    secret_opts =
      if Keyword.has_key?(opts, :env_fetcher) do
        [spec: spec, env_fetcher: Keyword.fetch!(opts, :env_fetcher)]
      else
        [spec: spec]
      end

    secrets
    |> Enum.filter(fn %Requirement{attributes: attrs} -> Map.get(attrs, :required, true) end)
    |> Enum.flat_map(fn %Requirement{name: name, attributes: attrs, sources: sources} ->
      env_name = Map.get(attrs, :env) || name |> Atom.to_string() |> String.upcase()

      case Runtime.secret(stack_module, name, secret_opts) do
        {:ok, _val} ->
          []

        {:error, _secret_error} ->
          [
            %Failure{
              kind: :secret,
              name: name,
              sources: sources,
              message:
                "Missing required secret #{inspect(name)} (env #{inspect(env_name)})#{format_sources(sources)}"
            }
          ]
      end
    end)
  end

  defp check_buckets(stack_module, %Spec{buckets: buckets}, validate_opts, bucket_probe) do
    Enum.flat_map(buckets, fn %Requirement{name: name, sources: sources} = req ->
      case fetch_bucket_handle(stack_module, name) do
        {:error, reason} ->
          [
            %Failure{
              kind: :bucket,
              name: name,
              sources: sources,
              message:
                "Missing runtime binding for bucket #{inspect(name)}: #{reason}#{format_sources(sources)}"
            }
          ]

        {:ok, handle} ->
          case safe_validate_bucket(handle, validate_opts) do
            {:error, reason} ->
              [
                %Failure{
                  kind: :bucket,
                  name: name,
                  sources: sources,
                  message:
                    "Invalid runtime configuration for bucket #{inspect(name)}: #{reason}#{format_sources(sources)}"
                }
              ]

            :ok ->
              run_bucket_probe(bucket_probe, req, handle)
          end
      end
    end)
  end

  defp safe_validate_bucket(handle, validate_opts) do
    Bucket.validate_config(handle.adapter, handle.config, validate_opts)
  rescue
    e -> {:error, "validator raised #{inspect(e.__struct__)} (details redacted)"}
  end

  defp fetch_bucket_handle(stack_module, name) do
    {:ok, Runtime.bucket(stack_module, name)}
  rescue
    e in ArgumentError -> {:error, Exception.message(e)}
  end

  defp run_bucket_probe(nil, _req, _handle), do: []

  defp run_bucket_probe(probe, %Requirement{name: name, sources: sources} = req, handle)
       when is_function(probe, 2) do
    result =
      try do
        probe.(req, handle)
      rescue
        e -> {:error, {:probe_exception, e.__struct__}}
      end

    case result do
      :ok ->
        []

      {:error, reason} ->
        [
          %Failure{
            kind: :bucket,
            name: name,
            sources: sources,
            message:
              "Bucket probe failed for #{inspect(name)}: #{format_reason(reason)}#{format_sources(sources)}"
          }
        ]
    end
  end

  defp check_emails(stack_module, %Spec{emails: emails}, validate_opts, email_probe) do
    Enum.flat_map(emails, fn %Requirement{name: name, sources: sources} = req ->
      case fetch_email_handle(stack_module, name) do
        {:error, reason} ->
          [
            %Failure{
              kind: :email,
              name: name,
              sources: sources,
              message:
                "Missing runtime binding for email #{inspect(name)}: #{reason}#{format_sources(sources)}"
            }
          ]

        {:ok, handle} ->
          case safe_validate_email(handle, validate_opts) do
            {:error, reason} ->
              [
                %Failure{
                  kind: :email,
                  name: name,
                  sources: sources,
                  message:
                    "Invalid runtime configuration for email #{inspect(name)}: #{reason}#{format_sources(sources)}"
                }
              ]

            :ok ->
              run_email_probe(email_probe, req, handle)
          end
      end
    end)
  end

  defp safe_validate_email(handle, validate_opts) do
    Email.validate_config(handle.adapter, handle.config, validate_opts)
  rescue
    e -> {:error, "validator raised #{inspect(e.__struct__)} (details redacted)"}
  end

  defp fetch_email_handle(stack_module, name) do
    {:ok, Runtime.email(stack_module, name)}
  rescue
    e in ArgumentError -> {:error, Exception.message(e)}
  end

  defp run_email_probe(nil, _req, _handle), do: []

  defp run_email_probe(probe, %Requirement{name: name, sources: sources} = req, handle)
       when is_function(probe, 2) do
    result =
      try do
        probe.(req, handle)
      rescue
        e -> {:error, {:probe_exception, e.__struct__}}
      end

    case result do
      :ok ->
        []

      {:error, reason} ->
        [
          %Failure{
            kind: :email,
            name: name,
            sources: sources,
            message:
              "Email probe failed for #{inspect(name)}: #{format_reason(reason)}#{format_sources(sources)}"
          }
        ]
    end
  end

  defp check_postgres(%Spec{postgres: postgres}, nil) when is_list(postgres), do: []

  defp check_postgres(%Spec{postgres: postgres}, db_probe) when is_function(db_probe, 1) do
    Enum.flat_map(postgres, fn %Requirement{name: name, attributes: attrs, sources: sources} = req ->
      result =
        try do
          db_probe.(req)
        rescue
          e -> {:error, {:probe_exception, e.__struct__}}
        end

      case result do
        :ok ->
          []

        {:ok, %{extensions: installed}} when is_list(installed) ->
          installed_set = MapSet.new(installed, &normalize_ext_atom/1)
          required_exts = Map.get(attrs, :extensions, [])
          ext_sources = Map.get(attrs, :extension_sources, %{})

          required_exts
          |> Enum.reject(&MapSet.member?(installed_set, normalize_ext_atom(&1)))
          |> Enum.map(fn missing_ext ->
            provenance = Map.get(ext_sources, missing_ext, sources)

            %Failure{
              kind: :postgres_extension,
              name: missing_ext,
              sources: provenance,
              message:
                "Missing Postgres extension #{inspect(missing_ext)}#{format_sources(provenance)}"
            }
          end)

        {:ok, _other} ->
          []

        {:error, reason} ->
          [
            %Failure{
              kind: :postgres,
              name: name,
              sources: sources,
              message:
                "Postgres probe failed for #{inspect(name)}: #{format_reason(reason)}#{format_sources(sources)}"
            }
          ]
      end
    end)
  end

  defp normalize_ext_atom(ext) when is_atom(ext), do: ext
  defp normalize_ext_atom(ext) when is_binary(ext), do: String.to_atom(ext)

  defp format_sources([]), do: ""

  defp format_sources(sources) do
    " (required by #{Enum.map_join(sources, ", ", &Provenance.format/1)})"
  end

  @safe_probe_atoms [
    :econnrefused,
    :econnreset,
    :ehostunreach,
    :enetunreach,
    :enoent,
    :eacces,
    :etimedout,
    :timeout,
    :nxdomain,
    :closed,
    :unauthorized,
    :forbidden,
    :not_found,
    :service_unavailable,
    :unreachable,
    :invalid_credentials,
    :connection_failed
  ]

  defp format_reason(atom) when atom in @safe_probe_atoms, do: Atom.to_string(atom)

  defp format_reason({:probe_exception, mod}) when is_atom(mod),
    do: "probe raised #{inspect(mod)} (details redacted)"

  defp format_reason({:http_status, status}) when is_integer(status),
    do: "HTTP status #{status}"

  defp format_reason(%{status: status}) when is_integer(status),
    do: "HTTP status #{status}"

  defp format_reason(%{__exception__: true, __struct__: mod}),
    do: "#{inspect(mod)} (details redacted)"

  defp format_reason({atom, _detail}) when atom in @safe_probe_atoms,
    do: "#{atom} (details redacted)"

  defp format_reason(_other),
    do: "probe error (details redacted)"
end
