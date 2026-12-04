defmodule AshInfra.Email.LocalLog do
  @moduledoc """
  Local development `AshInfra.Email` adapter that logs deliveries via `Logger`
  and optionally writes JSONL summaries to a local `:log_path` file or `:store` Agent.
  """

  @behaviour AshInfra.Email

  require Logger

  alias AshInfra.Email.Message

  @impl true
  def deliver(config, %Message{} = message) do
    cfg = normalize(config)
    from = message.from || Map.get(cfg, :from) || default_from(cfg)
    delivered = %{message | from: from}
    level = Map.get(cfg, :level, :info)

    unless Map.get(cfg, :quiet, false) do
      Logger.log(
        level,
        "[AshInfra.Email.LocalLog] to=#{inspect(delivered.to)} from=#{inspect(delivered.from)} subject=#{inspect(delivered.subject)}"
      )
    end

    if store = Map.get(cfg, :store) do
      Agent.update(store, &[delivered | &1])
    end

    if log_path = Map.get(cfg, :log_path) do
      :ok = File.mkdir_p(Path.dirname(log_path))

      entry =
        Jason.encode!(%{
          to: delivered.to,
          from: delivered.from,
          subject: delivered.subject,
          text: delivered.text,
          html: delivered.html
        })

      :ok = File.write(log_path, entry <> "\n", [:append])
    end

    {:ok, %{adapter: __MODULE__, message: delivered}}
  end

  @impl true
  def validate_config(_config, _opts), do: :ok

  defp default_from(cfg) do
    case Map.get(cfg, :domain) do
      domain when is_binary(domain) and domain != "" -> "noreply@#{domain}"
      _ -> "noreply@localhost"
    end
  end

  defp normalize(config) when is_map(config), do: config
  defp normalize(config) when is_list(config), do: Map.new(config)
end
