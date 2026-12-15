defmodule AshInfra.MixProject do
  use Mix.Project

  @version "0.1.0"

  def project do
    [
      app: :ash_infra,
      version: @version,
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      consolidate_protocols: Mix.env() != :test,
      deps: deps(),
      description:
        "Model your domain, derive the infra requirements. Explainable infrastructure contracts, verification, and runtime bindings for Ash."
    ]
  end

  def application do
    [
      extra_applications: [:logger, :crypto]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:spark, "~> 2.2"},
      {:ash, "~> 3.4"},
      {:jason, "~> 1.4"},
      {:igniter, "~> 0.6 or ~> 0.7 or ~> 0.8 or ~> 0.9", optional: true}
    ]
  end
end
