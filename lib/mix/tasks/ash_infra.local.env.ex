defmodule Mix.Tasks.AshInfra.Local.Env do
  @shortdoc "Generates collision-free local/worktree/CI env vars from AshInfra.Spec"

  @moduledoc """
  Consumes an `AshInfra.Spec` plus a `--namespace` slug (e.g. git worktree or CI job)
  and prints isolated Postgres DB names, S3/RustFS bucket names, a deterministic
  default port (overridable via `--port`), and HTTPS URL env vars.

  ## Usage

      mix ash_infra.local.env --stack MyApp.Infra --namespace feat-billing
      mix ash_infra.local.env --stack MyApp.Infra --namespace feat-billing --port 4040
      mix ash_infra.local.env --stack MyApp.Infra --namespace ci-main --partition 2 --format dotenv
  """

  use Mix.Task

  alias AshInfra.Consumers.Local
  alias Mix.AshInfra.CLI

  @impl true
  def run(args) do
    Mix.Task.run("compile")

    {opts, _rest, invalid} =
      OptionParser.parse(args,
        strict: [
          stack: :string,
          namespace: :string,
          partition: :string,
          format: :string,
          port: :integer,
          stage: :string,
          pg_host: :string,
          pg_port: :integer,
          s3_endpoint: :string,
          domain_suffix: :string
        ]
      )

    if invalid != [] do
      Mix.raise("Invalid options for mix ash_infra.local.env: #{inspect(invalid)}")
    end

    stack = CLI.resolve_stack!(opts)

    namespace =
      Keyword.get(opts, :namespace) ||
        Mix.raise("mix ash_infra.local.env requires `--namespace <slug>`")

    partition = Keyword.get(opts, :partition) || System.get_env("MIX_TEST_PARTITION")

    local_opts =
      opts
      |> Keyword.take([:port, :stage, :pg_host, :pg_port, :s3_endpoint, :domain_suffix])
      |> Keyword.put(:namespace, namespace)
      |> Keyword.put(:partition, partition)

    env = Local.generate(stack, local_opts)

    output =
      case Keyword.get(opts, :format, "shell") do
        "shell" ->
          Local.format_shell(env)

        "dotenv" ->
          Local.format_dotenv(env)

        other ->
          Mix.raise("Unsupported format #{inspect(other)}. Expected \"shell\" or \"dotenv\".")
      end

    Mix.shell().info(String.trim_trailing(output))
  end
end
