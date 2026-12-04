defmodule AshInfra.Email.Memory do
  @moduledoc """
  In-memory / mailbox-capture `AshInfra.Email` adapter for `async: true` ExUnit tests.

  By default, sends `{:ash_infra_email, name, %AshInfra.Email.Message{}}` to the
  configured `:pid` (defaults to `self()`). Optionally also appends delivered
  messages to a `:store` `Agent` started via `start_link/1`.
  """

  @behaviour AshInfra.Email

  alias AshInfra.Email.Message

  @doc """
  Starts an optional `Agent` capturing delivered messages in order.
  """
  @spec start_link(keyword()) :: Agent.on_start()
  def start_link(opts \\ []) do
    agent_opts = Keyword.take(opts, [:name])
    Agent.start_link(fn -> [] end, agent_opts)
  end

  @doc """
  Returns all messages captured by a `start_link/1` store in delivery order.
  """
  @spec sent(Agent.agent()) :: [Message.t()]
  def sent(store) do
    Agent.get(store, &Enum.reverse/1)
  end

  @impl true
  def deliver(config, %Message{} = message) do
    cfg = normalize(config)
    name = Map.get(cfg, :name, :mail)
    from = message.from || Map.get(cfg, :from)
    delivered = %{message | from: from}

    if store = Map.get(cfg, :store) do
      Agent.update(store, &[delivered | &1])
    end

    target_pid = Map.get(cfg, :pid, self())

    if is_pid(target_pid) and Process.alive?(target_pid) do
      send(target_pid, {:ash_infra_email, name, delivered})
    end

    {:ok, %{adapter: __MODULE__, message: delivered}}
  end

  @impl true
  def validate_config(_config, _opts), do: :ok

  defp normalize(config) when is_map(config), do: config
  defp normalize(config) when is_list(config), do: Map.new(config)
end
