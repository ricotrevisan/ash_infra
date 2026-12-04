defmodule Mix.Tasks.AshInfra.Inspect do
  @shortdoc "Prints an explainable report of the derived AshInfra.Spec"

  @moduledoc """
  Prints a human-readable, explainable breakdown of every derived infrastructure
  requirement and which Ash resource or extension required it.

  ## Usage

      mix ash_infra.inspect --stack MyApp.Infra
  """

  use Mix.Task

  alias Mix.AshInfra.CLI

  @impl true
  def run(args) do
    Mix.Task.run("compile")

    {opts, _rest, invalid} = OptionParser.parse(args, strict: [stack: :string])

    if invalid != [] do
      Mix.raise("Invalid options for mix ash_infra.inspect: #{inspect(invalid)}")
    end

    stack = CLI.resolve_stack!(opts)
    Mix.shell().info(AshInfra.Inspect.format(stack))
  end
end
