defmodule AshInfra.Email do
  @moduledoc """
  Behaviour and runtime API for outbound email capabilities.

  Application code resolves a runtime handle via `AshInfra.email(MyApp.Infra, :mail)`
  and delivers messages with `AshInfra.Email.deliver/2`.
  """

  defmodule Handle do
    @moduledoc "Runtime handle referencing a configured email capability."
    @type t :: %__MODULE__{
            stack: module() | nil,
            name: atom(),
            adapter: module(),
            config: map() | keyword()
          }

    @enforce_keys [:name, :adapter]
    defstruct [:stack, :name, :adapter, config: %{}]
  end

  defmodule Message do
    @moduledoc "Normalized outbound email message."
    @type t :: %__MODULE__{
            to: String.t() | [String.t()],
            from: String.t() | nil,
            subject: String.t(),
            text: String.t() | nil,
            html: String.t() | nil,
            headers: map()
          }

    defstruct [:to, :from, :subject, :text, :html, headers: %{}]

    @spec new(t() | map() | keyword()) :: t()
    def new(%__MODULE__{} = msg), do: msg
    def new(attrs) when is_map(attrs), do: struct(__MODULE__, attrs)
    def new(attrs) when is_list(attrs), do: struct(__MODULE__, attrs)
  end

  @type config :: map() | keyword()
  @type message :: Message.t() | map() | keyword()

  @callback deliver(config(), Message.t()) :: {:ok, term()} | {:error, term()}
  @callback validate_config(config(), keyword()) :: :ok | {:error, String.t()}

  @optional_callbacks [validate_config: 2]

  @doc """
  Delivers an email message through the runtime adapter referenced by `handle`.
  """
  @spec deliver(Handle.t(), message()) :: {:ok, term()} | {:error, term()}
  def deliver(%Handle{adapter: adapter, config: config}, message) do
    normalized = Message.new(message)
    adapter.deliver(config, normalized)
  end

  @doc """
  Validates an email adapter's runtime configuration without performing network I/O.
  """
  @spec validate_config(module(), config(), keyword()) :: :ok | {:error, String.t()}
  def validate_config(adapter, config, opts \\ []) when is_atom(adapter) do
    cond do
      not Code.ensure_loaded?(adapter) ->
        {:error, "Email adapter #{inspect(adapter)} is not loaded"}

      not function_exported?(adapter, :deliver, 2) ->
        {:error, "Module #{inspect(adapter)} does not implement AshInfra.Email"}

      function_exported?(adapter, :validate_config, 2) ->
        adapter.validate_config(config, opts)

      true ->
        :ok
    end
  end
end
