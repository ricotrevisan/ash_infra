defmodule AshInfra.Email.CloudflareHTTPS do
  @moduledoc """
  `AshInfra.Email` adapter for Cloudflare Email Sending over HTTPS (port 443).

  Resolves account ID and API token purely at runtime from environment variables,
  builds a validated HTTPS request specification & JSON payload, and delegates
  actual HTTP execution to a configurable `:http_client` callback (avoiding heavy
  HTTP client dependencies in v0.1).

  API tokens are excluded from `Inspect` output and never appear in error messages.
  """

  @behaviour AshInfra.Email

  alias AshInfra.Email.Message

  @default_base_url "https://api.cloudflare.com/client/v4"

  defmodule Request do
    @moduledoc "Prepared HTTPS delivery request for Cloudflare Email Sending."

    @derive {Inspect, except: [:headers]}
    defstruct [:method, :url, :headers, :body, :payload, :domain]
  end

  @doc """
  Builds a validated `%AshInfra.Email.CloudflareHTTPS.Request{}` for `message`.
  """
  @spec build_request(map() | keyword(), Message.t(), keyword()) ::
          {:ok, Request.t()} | {:error, String.t()}
  def build_request(config, %Message{} = message, opts \\ []) do
    cfg = normalize(config)
    env_fetcher = resolve_env_fetcher(cfg, opts)

    with {:ok, resolved} <- resolve_runtime(cfg, env_fetcher) do
      from = message.from || resolved.from || "noreply@#{resolved.domain}"
      to_list = List.wrap(message.to)

      payload =
        %{
          "from" => from,
          "to" => to_list,
          "subject" => message.subject
        }
        |> maybe_put("text", message.text)
        |> maybe_put("html", message.html)
        |> maybe_put_headers(message.headers)

      url =
        "#{String.trim_trailing(resolved.base_url, "/")}/accounts/#{resolved.account_id}/email/sending/send"

      headers = [
        {"authorization", "Bearer #{resolved.api_token}"},
        {"content-type", "application/json"}
      ]

      {:ok,
       %Request{
         method: :post,
         url: url,
         headers: headers,
         body: Jason.encode!(payload),
         payload: payload,
         domain: resolved.domain
       }}
    end
  end

  @impl true
  def deliver(config, %Message{} = message) do
    cfg = normalize(config)

    with {:ok, request} <- build_request(cfg, message) do
      case Map.get(cfg, :http_client) do
        fun when is_function(fun, 1) ->
          fun.(request)

        nil ->
          {:error, :http_client_not_configured}

        _other ->
          {:error, :invalid_http_client}
      end
    end
  end

  @impl true
  def validate_config(config, opts) do
    cfg = normalize(config)
    env_fetcher = resolve_env_fetcher(cfg, opts)

    with {:ok, _} <- resolve_runtime(cfg, env_fetcher) do
      if is_function(Map.get(cfg, :http_client), 1) do
        :ok
      else
        {:error, "CloudflareHTTPS email adapter requires an :http_client function (arity 1)"}
      end
    end
  end

  defp resolve_env_fetcher(cfg, opts) do
    case Keyword.get(opts, :env_fetcher) || Map.get(cfg, :env_fetcher) do
      fun when is_function(fun, 1) -> fun
      _ -> &System.get_env/1
    end
  end

  defp resolve_runtime(cfg, env_fetcher) do
    account_id_env = Map.get(cfg, :account_id_env, "CLOUDFLARE_ACCOUNT_ID")
    api_token_env = Map.get(cfg, :api_token_env, "CLOUDFLARE_API_TOKEN")
    domain_env = Map.get(cfg, :domain_env, "EMAIL_DOMAIN")

    account_id = fetch_val(cfg, :account_id, account_id_env, env_fetcher)
    api_token = fetch_val(cfg, :api_token, api_token_env, env_fetcher)
    domain = fetch_val(cfg, :domain, domain_env, env_fetcher)
    base_url = Map.get(cfg, :base_url, @default_base_url)

    cond do
      blank?(domain) ->
        {:error,
         "CloudflareHTTPS email adapter missing sending domain (env: #{inspect(domain_env)})"}

      blank?(account_id) ->
        {:error,
         "CloudflareHTTPS email adapter missing account_id (env: #{inspect(account_id_env)})"}

      blank?(api_token) ->
        {:error,
         "CloudflareHTTPS email adapter missing api_token (env: #{inspect(api_token_env)})"}

      not String.starts_with?(base_url, "https://") ->
        {:error, "CloudflareHTTPS email adapter requires an https:// base_url (port 443)"}

      true ->
        {:ok,
         %{
           account_id: account_id,
           api_token: api_token,
           domain: domain,
           from: Map.get(cfg, :from),
           base_url: base_url
         }}
    end
  end

  defp fetch_val(cfg, key, env_name, env_fetcher) do
    case Map.get(cfg, key) do
      val when is_binary(val) and byte_size(val) > 0 ->
        val

      _ ->
        case env_fetcher.(env_name) do
          val when is_binary(val) and byte_size(val) > 0 -> val
          _ -> nil
        end
    end
  end

  defp blank?(nil), do: true
  defp blank?(str) when is_binary(str), do: String.trim(str) == ""

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)

  defp maybe_put_headers(map, headers) when map_size(headers) == 0, do: map
  defp maybe_put_headers(map, headers), do: Map.put(map, "headers", headers)

  defp normalize(config) when is_map(config), do: config
  defp normalize(config) when is_list(config), do: Map.new(config)
end
