defmodule AshInfra.Intent do
  @moduledoc """
  Behaviour for the Inverted Extension Intent Protocol.

  Any Ash extension, domain library, or custom module can implement `AshInfra.Intent`
  to emit `%AshInfra.Requirement{}` structs from a module (such as an `Ash.Resource`
  or `AshInfra.Stack`).

  Extensions added to an `Ash.Resource` that implement `AshInfra.Intent` are
  automatically discovered and invoked during `AshInfra.Spec.build/2`. Additional
  intent modules can also be registered via `intents [...]` on `AshInfra.Stack`
  or passed via `intents: [...]` to `AshInfra.Spec.build/2`.
  """

  alias AshInfra.Requirement

  @doc """
  Returns zero or more infrastructure requirements derived from `module`.
  """
  @callback infra_intent(module()) :: [Requirement.t()]

  @doc """
  Returns true if `module` implements the `AshInfra.Intent` behaviour callback.
  """
  @spec intent_module?(module()) :: boolean()
  def intent_module?(module) when is_atom(module) do
    Code.ensure_loaded?(module) and function_exported?(module, :infra_intent, 1)
  end

  @doc """
  Safely invokes `intent_module.infra_intent(target_module)` and validates the result.
  """
  @spec extract(module(), module()) :: [Requirement.t()]
  def extract(intent_module, target_module)
      when is_atom(intent_module) and is_atom(target_module) do
    if intent_module?(intent_module) do
      intent_module.infra_intent(target_module)
      |> List.wrap()
      |> Enum.filter(&match?(%Requirement{}, &1))
    else
      []
    end
  end
end
