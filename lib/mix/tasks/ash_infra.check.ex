defmodule Mix.Tasks.AshInfra.Check do
  @shortdoc "Verifies AshInfra stack contracts, resource usage, and .env.schema keys"

  @moduledoc """
  Verifies all `AshInfra.Resource` capability references against the declared
  `AshInfra.Stack`, validates `.env.schema` keys when configured, and checks
  for secret-value hygiene.

  ## Usage

      mix ash_infra.check --stack MyApp.Infra
      mix ash_infra.check --stack MyApp.Infra --schema-path .env.schema
      mix ash_infra.check --stack MyApp.Infra --no-schema
  """

  use Mix.Task

  alias AshInfra.Error
  alias Mix.AshInfra.CLI

  @impl true
  def run(args) do
    Mix.Task.run("compile")

    {opts, _rest, invalid} =
      OptionParser.parse(args,
        strict: [stack: :string, schema_path: :string, schema: :boolean]
      )

    if invalid != [] do
      Mix.raise("Invalid options for mix ash_infra.check: #{inspect(invalid)}")
    end

    stack = CLI.resolve_stack!(opts)

    verify_opts =
      cond do
        Keyword.get(opts, :schema) == false -> [schema_path: false]
        Keyword.has_key?(opts, :schema_path) -> [schema_path: Keyword.fetch!(opts, :schema_path)]
        true -> []
      end

    case AshInfra.verify(stack, verify_opts) do
      :ok ->
        Mix.shell().info("AshInfra check passed for #{inspect(stack)}.")

      {:error, errors} ->
        lines = Enum.map_join(errors, "\n", fn err -> "  * #{Error.format(err)}" end)

        Mix.raise("""
        AshInfra check failed for #{inspect(stack)} (#{length(errors)} error(s)):
        #{lines}
        """)
    end
  end
end
