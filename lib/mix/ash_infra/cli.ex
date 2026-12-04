defmodule Mix.AshInfra.CLI do
  @moduledoc false

  alias AshInfra.Stack.Info

  @doc """
  Resolves the `AshInfra.Stack` module from `--stack` CLI option or
  `Application.get_env(:ash_infra, :default_stack)`.
  """
  @spec resolve_stack!(keyword()) :: module()
  def resolve_stack!(opts) do
    stack =
      case Keyword.get(opts, :stack) do
        nil ->
          Application.get_env(:ash_infra, :default_stack)

        mod when is_atom(mod) ->
          mod

        name when is_binary(name) ->
          Module.concat([name])
      end

    cond do
      is_nil(stack) ->
        Mix.raise(
          "No AshInfra.Stack specified. Pass `--stack MyApp.Infra` or configure `config :ash_infra, default_stack: MyApp.Infra`."
        )

      not Info.stack?(stack) ->
        Mix.raise("Module #{inspect(stack)} is not a compiled AshInfra.Stack module.")

      true ->
        stack
    end
  end
end
