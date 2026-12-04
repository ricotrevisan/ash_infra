defmodule AshInfra.Resource.Verifiers.ValidateUsage do
  @moduledoc """
  Compile-time Spark verifier for `AshInfra.Resource`.
  """

  use Spark.Dsl.Verifier

  alias AshInfra.Resource.Entities.UsesBucket
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @valid_access [:read, :write, :delete, :list]

  @impl true
  def verify(dsl_state) do
    module = Verifier.get_persisted(dsl_state, :module)
    entities = Verifier.get_entities(dsl_state, [:infra])

    Enum.reduce_while(entities, :ok, fn
      %UsesBucket{name: name, access: access}, :ok ->
        invalid = Enum.reject(access, &(&1 in @valid_access))

        cond do
          access == [] ->
            {:halt,
             {:error,
              DslError.exception(
                module: module,
                path: [:infra, :uses_bucket, name, :access],
                message: "uses_bucket #{inspect(name)} access list must not be empty"
              )}}

          invalid != [] ->
            {:halt,
             {:error,
              DslError.exception(
                module: module,
                path: [:infra, :uses_bucket, name, :access],
                message:
                  "uses_bucket #{inspect(name)} has invalid access permissions #{inspect(invalid)}; allowed: #{inspect(@valid_access)}"
              )}}

          true ->
            {:cont, :ok}
        end

      _other, :ok ->
        {:cont, :ok}
    end)
  end
end
