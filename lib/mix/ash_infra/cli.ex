defmodule Mix.AshInfra.CLI do
  @moduledoc false

  alias AshInfra.Stack.Info

  @doc """
  Resolves the `AshInfra.Stack` module in the following priority order:

  1. Explicit `--stack` CLI option
  2. `Application.get_env(:ash_infra, :default_stack)`
  3. Current Mix project app's `:ash_infra_stacks` (`config :<app>, ash_infra_stacks: [MyApp.Infra]`)
  4. Any loaded application's `:ash_infra_stacks` configuration
  """
  @spec resolve_stack!(keyword()) :: module()
  def resolve_stack!(opts) do
    stack =
      case Keyword.get(opts, :stack) do
        nil ->
          discover_default_stack()

        mod when is_atom(mod) ->
          mod

        name when is_binary(name) ->
          Module.concat([name])
      end

    cond do
      is_nil(stack) ->
        app = current_mix_app() || :my_app

        Mix.raise("""
        No AshInfra.Stack specified or configured.

        Pass `--stack MyApp.Infra`, or configure your default stack in `config/config.exs`:

            config :#{app}, ash_infra_stacks: [MyApp.Infra]

        Or:

            config :ash_infra, default_stack: MyApp.Infra
        """)

      not Info.stack?(stack) ->
        Mix.raise("Module #{inspect(stack)} is not a compiled AshInfra.Stack module.")

      true ->
        stack
    end
  end

  @doc """
  Returns the default configured `AshInfra.Stack` module, or `nil` if none is configured.
  """
  @spec discover_default_stack() :: module() | nil
  def discover_default_stack do
    Application.get_env(:ash_infra, :default_stack) ||
      stack_from_app(current_mix_app()) ||
      stack_from_any_loaded_app()
  end

  defp stack_from_app(nil), do: nil

  defp stack_from_app(app) when is_atom(app) do
    case Application.get_env(app, :ash_infra_stacks) do
      [first | _] when is_atom(first) -> first
      stack when is_atom(stack) and not is_nil(stack) -> stack
      _ -> nil
    end
  end

  defp stack_from_any_loaded_app do
    Application.loaded_applications()
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()
    |> Enum.find_value(&stack_from_app/1)
  end

  defp current_mix_app do
    if Code.ensure_loaded?(Mix.Project) do
      Mix.Project.config()[:app]
    end
  rescue
    _ -> nil
  end
end
