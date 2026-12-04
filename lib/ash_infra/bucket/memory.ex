defmodule AshInfra.Bucket.Memory do
  @moduledoc """
  In-memory `AshInfra.Bucket` adapter backed by an `Agent` or ETS table.

  Designed to be `async: true` ExUnit-safe:
  - Pass `store: pid` (from `start_link/1`) to share state across processes in a test.
  - Pass `table: ets_table` to use a caller-owned ETS table.
  - Omit both to automatically isolate storage per calling process via a linked Agent
    stored in the process dictionary, so concurrent tests never collide and state
    is cleaned up automatically when the process exits.
  """

  @behaviour AshInfra.Bucket

  @doc """
  Starts an isolated in-memory bucket store `Agent`.
  """
  @spec start_link(keyword()) :: Agent.on_start()
  def start_link(opts \\ []) do
    initial = Keyword.get(opts, :initial, %{})
    agent_opts = Keyword.take(opts, [:name])
    Agent.start_link(fn -> initial end, agent_opts)
  end

  @impl true
  def put(config, key, data, _opts) when is_binary(key) do
    binary = IO.iodata_to_binary(data)
    full_key = prefixed_key(config, key)

    case resolve_backend(config) do
      {:ets, table} ->
        :ets.insert(table, {full_key, binary})
        :ok

      {:agent, store} ->
        Agent.update(store, &Map.put(&1, full_key, binary))
        :ok
    end
  end

  @impl true
  def get(config, key) when is_binary(key) do
    full_key = prefixed_key(config, key)

    case resolve_backend(config) do
      {:ets, table} ->
        case :ets.lookup(table, full_key) do
          [{^full_key, value}] -> {:ok, value}
          [] -> {:error, :not_found}
        end

      {:agent, store} ->
        case Agent.get(store, &Map.fetch(&1, full_key)) do
          {:ok, value} -> {:ok, value}
          :error -> {:error, :not_found}
        end
    end
  end

  @impl true
  def delete(config, key) when is_binary(key) do
    full_key = prefixed_key(config, key)

    case resolve_backend(config) do
      {:ets, table} ->
        :ets.delete(table, full_key)
        :ok

      {:agent, store} ->
        Agent.update(store, &Map.delete(&1, full_key))
        :ok
    end
  end

  @impl true
  def list(config, opts) do
    prefix = Keyword.get(opts, :prefix, "")
    base_prefix = Map.get(normalize(config), :prefix, "")
    full_prefix = base_prefix <> prefix

    keys =
      case resolve_backend(config) do
        {:ets, table} ->
          :ets.tab2list(table) |> Enum.map(&elem(&1, 0))

        {:agent, store} ->
          Agent.get(store, &Map.keys/1)
      end

    matching =
      keys
      |> Enum.filter(&String.starts_with?(&1, full_prefix))
      |> Enum.map(&strip_prefix(&1, base_prefix))
      |> Enum.sort()

    {:ok, matching}
  end

  @impl true
  def validate_config(_config, _opts), do: :ok

  defp resolve_backend(config) do
    cfg = normalize(config)

    cond do
      Map.has_key?(cfg, :table) and not is_nil(cfg.table) ->
        {:ets, cfg.table}

      Map.has_key?(cfg, :store) and not is_nil(cfg.store) ->
        {:agent, cfg.store}

      true ->
        bucket_id = Map.get(cfg, :bucket) || Map.get(cfg, :name) || :default
        pdict_key = {__MODULE__, :store, bucket_id}

        store =
          case Process.get(pdict_key) do
            pid when is_pid(pid) ->
              if Process.alive?(pid), do: pid, else: start_process_store(pdict_key)

            _ ->
              start_process_store(pdict_key)
          end

        {:agent, store}
    end
  end

  defp start_process_store(pdict_key) do
    {:ok, pid} = start_link()
    Process.put(pdict_key, pid)
    pid
  end

  defp prefixed_key(config, key) do
    prefix = Map.get(normalize(config), :prefix, "")
    prefix <> key
  end

  defp strip_prefix(key, ""), do: key

  defp strip_prefix(key, prefix) do
    String.replace_prefix(key, prefix, "")
  end

  defp normalize(config) when is_map(config), do: config
  defp normalize(config) when is_list(config), do: Map.new(config)
end
