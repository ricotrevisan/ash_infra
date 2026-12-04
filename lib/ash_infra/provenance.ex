defmodule AshInfra.Provenance do
  @moduledoc """
  Explains why an infrastructure requirement exists in an `AshInfra.Spec`.

  Every derived or declared requirement carries one or more `%AshInfra.Provenance{}`
  entries identifying the Ash resource or stack module, the extension/intent extractor
  that produced it, and a human-readable reason.
  """

  @type t :: %__MODULE__{
          resource: module() | nil,
          stack: module() | nil,
          extension: module() | nil,
          reason: String.t() | nil
        }

  defstruct [:resource, :stack, :extension, :reason]

  @doc """
  Builds a provenance struct.
  """
  @spec new(keyword() | map()) :: t()
  def new(attrs) do
    struct!(__MODULE__, attrs)
  end

  @doc """
  Formats provenance concisely for error messages and inspection output.
  """
  @spec format(t()) :: String.t()
  def format(%__MODULE__{} = p) do
    owner =
      cond do
        p.resource -> inspect(p.resource)
        p.stack -> inspect(p.stack)
        true -> "unknown"
      end

    via =
      if p.extension do
        " via #{inspect(p.extension)}"
      else
        ""
      end

    reason =
      if is_binary(p.reason) and p.reason != "" do
        " (#{p.reason})"
      else
        ""
      end

    "#{owner}#{via}#{reason}"
  end

  @doc """
  Returns a deterministic sort key for stable spec/manifest ordering.
  """
  @spec sort_key(t()) :: {String.t(), String.t(), String.t(), String.t()}
  def sort_key(%__MODULE__{} = p) do
    {
      module_name(p.resource),
      module_name(p.stack),
      module_name(p.extension),
      p.reason || ""
    }
  end

  @doc """
  Converts provenance into a canonical map suitable for JSON serialization.
  """
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = p) do
    %{
      "extension" => module_name_or_nil(p.extension),
      "reason" => p.reason,
      "resource" => module_name_or_nil(p.resource),
      "stack" => module_name_or_nil(p.stack)
    }
  end

  defp module_name(nil), do: ""
  defp module_name(mod) when is_atom(mod), do: inspect(mod)

  defp module_name_or_nil(nil), do: nil
  defp module_name_or_nil(mod) when is_atom(mod), do: inspect(mod)
end
