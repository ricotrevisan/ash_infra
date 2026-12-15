defmodule Mix.Tasks.AshInfra.Emit do
  @shortdoc "Emits deterministic AshInfra manifest JSON or thin OpenTofu files"

  @moduledoc """
  Emits a deterministic, zero-secret `ash_infra.json` manifest or thin OpenTofu
  `.tf` + `.tfvars.json` files from an `AshInfra.Stack`.

  ## Usage

      mix ash_infra.emit --stack MyApp.Infra
      mix ash_infra.emit --migrations priv/repo/migrations
      mix ash_infra.emit --check  # compare the JSON on disk without writing
      mix ash_infra.emit --stack MyApp.Infra --output path/to/ash_infra.json
      mix ash_infra.emit --stack MyApp.Infra --format opentofu --out infra/generated
  """

  use Mix.Task

  alias AshInfra.Consumers.OpenTofu
  alias AshInfra.Manifest
  alias Mix.AshInfra.CLI

  @impl true
  def run(args) do
    Mix.Task.run("compile")

    {opts, _rest, invalid} =
      OptionParser.parse(args,
        strict: [
          stack: :string,
          format: :string,
          output: :string,
          out: :string,
          check: :boolean,
          migrations: :string
        ]
      )

    if invalid != [] do
      Mix.raise("Invalid options for mix ash_infra.emit: #{inspect(invalid)}")
    end

    stack = CLI.resolve_stack!(opts)
    format = Keyword.get(opts, :format, "json")

    case format do
      "json" ->
        output = Keyword.get(opts, :output) || Keyword.get(opts, :out) || "ash_infra.json"

        manifest_opts = Keyword.take(opts, [:migrations])

        if opts[:check] do
          unless File.read(output) == {:ok, Manifest.to_json(stack, manifest_opts)} do
            Mix.raise(
              "Manifest #{output} is missing, unreadable or stale. Run mix ash_infra.emit with the same options except --check."
            )
          end

          Mix.shell().info("AshInfra manifest #{output} is up to date.")
        else
          :ok = Manifest.write(stack, output, manifest_opts)
          Mix.shell().info("Wrote AshInfra manifest to #{output}")
        end

      "opentofu" ->
        if opts[:migrations], do: Mix.raise("--migrations only supports JSON manifests")
        if opts[:check], do: Mix.raise("--check only supports JSON manifests")

        out_dir = Keyword.get(opts, :out) || Keyword.get(opts, :output) || "infra/generated"
        {:ok, paths} = OpenTofu.write(stack, out_dir)

        Enum.each(paths, fn path ->
          Mix.shell().info("Wrote #{path}")
        end)

      other ->
        Mix.raise("Unsupported format #{inspect(other)}. Expected \"json\" or \"opentofu\".")
    end
  end
end
