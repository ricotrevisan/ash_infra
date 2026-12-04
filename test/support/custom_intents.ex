defmodule TestApp.CustomSearchExtension do
  @moduledoc false
  use Spark.Dsl.Extension

  @behaviour AshInfra.Intent

  alias AshInfra.{Provenance, Requirement}

  @impl true
  def infra_intent(resource) do
    provenance =
      Provenance.new(
        resource: resource,
        extension: __MODULE__,
        reason: "full-text trigram search enabled"
      )

    [
      Requirement.new(
        :postgres,
        :db,
        %{
          extensions: [:pg_trgm],
          extension_sources: %{pg_trgm: [provenance]}
        },
        [provenance]
      )
    ]
  end
end

defmodule TestApp.ExtraMetricsIntent do
  @moduledoc false
  @behaviour AshInfra.Intent

  alias AshInfra.{Provenance, Requirement}

  @impl true
  def infra_intent(module) do
    if AshInfra.Stack.Info.stack?(module) do
      [
        Requirement.new(
          :custom,
          :metrics_sink,
          %{protocol: :otlp},
          [
            Provenance.new(
              stack: module,
              extension: __MODULE__,
              reason: "registered custom metrics intent"
            )
          ]
        )
      ]
    else
      []
    end
  end
end
