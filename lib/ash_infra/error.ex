defmodule AshInfra.Error do
  @moduledoc """
  Structured error representation for AshInfra verification and contract violations.
  """

  alias AshInfra.Provenance

  @type t :: %__MODULE__{
          code: atom(),
          message: String.t(),
          kind: atom() | nil,
          name: atom() | nil,
          stack: module() | nil,
          resource: module() | nil,
          sources: [Provenance.t()],
          details: map()
        }

  @enforce_keys [:code, :message]
  defstruct [:code, :message, :kind, :name, :stack, :resource, sources: [], details: %{}]

  @doc """
  Formats an error with provenance for terminal or exception output.
  """
  @spec format(t()) :: String.t()
  def format(%__MODULE__{} = error) do
    source_line =
      case error.sources do
        [] ->
          ""

        sources ->
          formatted = Enum.map_join(sources, ", ", &Provenance.format/1)
          " [required by #{formatted}]"
      end

    "[#{error.code}] #{error.message}#{source_line}"
  end
end

defmodule AshInfra.VerificationError do
  @moduledoc """
  Raised by `AshInfra.verify!/2` when verification fails.
  """

  alias AshInfra.Error

  defexception [:stack, :errors, :message]

  @impl true
  def exception(opts) do
    stack = Keyword.fetch!(opts, :stack)
    errors = Keyword.fetch!(opts, :errors)

    formatted =
      Enum.map_join(errors, "\n", fn error ->
        "  * #{Error.format(error)}"
      end)

    message = """
    AshInfra verification failed for #{inspect(stack)} (#{length(errors)} error(s)):
    #{formatted}
    """

    %__MODULE__{
      stack: stack,
      errors: errors,
      message: String.trim_trailing(message)
    }
  end
end

defmodule AshInfra.SecretError do
  @moduledoc """
  Raised by `AshInfra.secret!/3` when a required secret is missing or undeclared.
  Never includes secret values.
  """

  alias AshInfra.Provenance

  defexception [:stack, :name, :env, :sources, :message]

  @impl true
  def exception(opts) do
    stack = Keyword.get(opts, :stack)
    name = Keyword.get(opts, :name)
    env = Keyword.get(opts, :env)
    sources = Keyword.get(opts, :sources, [])
    custom_message = Keyword.get(opts, :message)

    provenance_text =
      case sources do
        [] -> ""
        list -> " (required by #{Enum.map_join(list, ", ", &Provenance.format/1)})"
      end

    message =
      custom_message ||
        "Missing required secret #{inspect(name)} from environment variable #{inspect(env)} in #{inspect(stack)}#{provenance_text}"

    %__MODULE__{
      stack: stack,
      name: name,
      env: env,
      sources: sources,
      message: message
    }
  end
end

defmodule AshInfra.PreflightError do
  @moduledoc """
  Raised by `AshInfra.preflight!/2` when runtime boot preflight checks fail.
  """

  defexception [:stack, :failures, :message]

  @impl true
  def exception(opts) do
    stack = Keyword.fetch!(opts, :stack)
    failures = Keyword.fetch!(opts, :failures)

    lines =
      Enum.map_join(failures, "\n", fn failure ->
        "  * #{failure.message}"
      end)

    message = """
    AshInfra preflight failed for #{inspect(stack)} (#{length(failures)} failure(s)):
    #{lines}
    """

    %__MODULE__{
      stack: stack,
      failures: failures,
      message: String.trim_trailing(message)
    }
  end
end
