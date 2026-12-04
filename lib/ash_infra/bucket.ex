defmodule AshInfra.Bucket do
  @moduledoc """
  Behaviour and runtime API for object storage bucket capabilities.

  Resources and application code call `AshInfra.bucket(MyApp.Infra, :uploads)`
  and pass the returned `%AshInfra.Bucket.Handle{}` to `put/4`, `get/2`,
  `delete/2`, and `list/2`. The concrete adapter (`Memory`, `LocalFS`, `S3Config`,
  or a custom adapter) is resolved purely at runtime.
  """

  defmodule Handle do
    @moduledoc "Runtime handle referencing a configured bucket capability."
    @type t :: %__MODULE__{
            stack: module() | nil,
            name: atom(),
            adapter: module(),
            config: map() | keyword()
          }

    @enforce_keys [:name, :adapter]
    defstruct [:stack, :name, :adapter, config: %{}]
  end

  @type config :: map() | keyword()
  @type key :: String.t()

  @callback put(config(), key(), iodata(), keyword()) :: :ok | {:error, term()}
  @callback get(config(), key()) :: {:ok, binary()} | {:error, :not_found | term()}
  @callback delete(config(), key()) :: :ok | {:error, term()}
  @callback list(config(), keyword()) :: {:ok, [String.t()]} | {:error, term()}
  @callback validate_config(config(), keyword()) :: :ok | {:error, String.t()}

  @optional_callbacks [validate_config: 2]

  @doc """
  Stores `data` under `key` in the bucket referenced by `handle`.
  """
  @spec put(Handle.t(), key(), iodata(), keyword()) :: :ok | {:error, term()}
  def put(%Handle{adapter: adapter, config: config}, key, data, opts \\ [])
      when is_binary(key) do
    adapter.put(config, key, data, opts)
  end

  @doc """
  Reads the binary stored under `key` from the bucket referenced by `handle`.
  """
  @spec get(Handle.t(), key()) :: {:ok, binary()} | {:error, :not_found | term()}
  def get(%Handle{adapter: adapter, config: config}, key) when is_binary(key) do
    adapter.get(config, key)
  end

  @doc """
  Deletes `key` from the bucket referenced by `handle`.
  """
  @spec delete(Handle.t(), key()) :: :ok | {:error, term()}
  def delete(%Handle{adapter: adapter, config: config}, key) when is_binary(key) do
    adapter.delete(config, key)
  end

  @doc """
  Lists object keys in the bucket referenced by `handle`.

  ## Options

  - `:prefix` - optional key prefix filter
  """
  @spec list(Handle.t(), keyword()) :: {:ok, [String.t()]} | {:error, term()}
  def list(%Handle{adapter: adapter, config: config}, opts \\ []) do
    adapter.list(config, opts)
  end

  @doc """
  Validates an adapter's runtime configuration without performing network I/O.
  """
  @spec validate_config(module(), config(), keyword()) :: :ok | {:error, String.t()}
  def validate_config(adapter, config, opts \\ []) when is_atom(adapter) do
    cond do
      not Code.ensure_loaded?(adapter) ->
        {:error, "Bucket adapter #{inspect(adapter)} is not loaded"}

      not Enum.all?([put: 4, get: 2, delete: 2, list: 2], fn {fun, arity} ->
        function_exported?(adapter, fun, arity)
      end) ->
        {:error, "Module #{inspect(adapter)} does not implement AshInfra.Bucket"}

      function_exported?(adapter, :validate_config, 2) ->
        adapter.validate_config(config, opts)

      true ->
        :ok
    end
  end
end
