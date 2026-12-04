defmodule AshInfra.Stack.Info do
  @moduledoc """
  Introspection helpers for `AshInfra.Stack` modules.
  """

  alias AshInfra.Stack.Entities.{App, Bucket, Email, Postgres, Secret}
  alias Spark.Dsl.Extension

  @spec apps(module()) :: [App.t()]
  def apps(stack) do
    capabilities(stack) |> Enum.filter(&match?(%App{}, &1))
  end

  @spec postgres(module()) :: [Postgres.t()]
  def postgres(stack) do
    capabilities(stack) |> Enum.filter(&match?(%Postgres{}, &1))
  end

  @spec buckets(module()) :: [Bucket.t()]
  def buckets(stack) do
    capabilities(stack) |> Enum.filter(&match?(%Bucket{}, &1))
  end

  @spec emails(module()) :: [Email.t()]
  def emails(stack) do
    capabilities(stack) |> Enum.filter(&match?(%Email{}, &1))
  end

  @spec secrets(module()) :: [Secret.t()]
  def secrets(stack) do
    capabilities(stack) |> Enum.filter(&match?(%Secret{}, &1))
  end

  @spec capabilities(module()) :: [struct()]
  def capabilities(stack) do
    Extension.get_entities(stack, [:capabilities])
  end

  @spec intents(module()) :: [module()]
  def intents(stack) do
    Extension.get_opt(stack, [:capabilities], :intents, [])
  end

  @spec domains(module()) :: [module()]
  def domains(stack) do
    stack
    |> apps()
    |> Enum.flat_map(& &1.domains)
    |> Enum.uniq()
  end

  @spec secrets_schema_path(module()) :: String.t() | nil
  def secrets_schema_path(stack) do
    Extension.get_opt(stack, [:secrets], :schema_path, nil)
  end

  @spec required_secret_names(module()) :: [atom()]
  def required_secret_names(stack) do
    Extension.get_opt(stack, [:secrets], :required, [])
  end

  @spec secrets_default_source(module()) :: atom()
  def secrets_default_source(stack) do
    case Extension.get_opt(stack, [:secrets], :source, nil) do
      nil -> if secrets_schema_path(stack), do: :varlock, else: :env
      source -> source
    end
  end

  @doc """
  Returns true if the given module uses `AshInfra.Stack`.
  """
  @spec stack?(module()) :: boolean()
  def stack?(module) when is_atom(module) do
    Code.ensure_loaded?(module) and
      function_exported?(module, :spark_is, 0) and
      module.spark_is() == AshInfra.Stack
  end
end
