defmodule AshInfra do
  @moduledoc """
  **Model your domain, derive the infra requirements.**

  AshInfra extends Ash's declarative philosophy one layer down:
  1. Declare capability contracts in an `AshInfra.Stack` and capability usage in
     `Ash.Resource` modules via `AshInfra.Resource` (referencing capabilities by
     atom only for zero compile-time cycles).
  2. Derive an explainable `%AshInfra.Spec{}` (`AshInfra.spec/2`) with full Ash
     provenance across stack declarations, resource usage, Ash extensions, and
     custom `AshInfra.Intent` implementations.
  3. Verify app↔capability contracts and `.env.schema` keys (`AshInfra.verify/2`).
  4. Resolve runtime adapters purely at boot/runtime (`AshInfra.ConfigProvider`,
     `AshInfra.bucket/2`, `AshInfra.email/2`, `AshInfra.secret!/3`) and validate
     live readiness with `AshInfra.preflight!/2`.
  5. Emit deterministic, zero-secret manifests (`AshInfra.Manifest`) and feed thin
     consumers (`AshInfra.Consumers.Local`, `AshInfra.Consumers.OpenTofu`).
  """

  alias AshInfra.{Manifest, Preflight, Runtime, Spec, Verifier}

  @doc """
  Builds an explainable `%AshInfra.Spec{}` for `stack_module`.
  """
  @spec spec(module(), keyword()) :: Spec.t()
  defdelegate spec(stack_module, opts \\ []), to: Spec, as: :build

  @doc """
  Verifies all resource↔stack contracts, `.env.schema` keys, and secret hygiene.
  """
  @spec verify(module(), keyword()) :: :ok | {:error, [AshInfra.Error.t()]}
  defdelegate verify(stack_module, opts \\ []), to: Verifier

  @doc """
  Same as `verify/2`, raising `AshInfra.VerificationError` on failure.
  """
  @spec verify!(module(), keyword()) :: :ok
  defdelegate verify!(stack_module, opts \\ []), to: Verifier

  @doc """
  Runs boot-time release preflight checks against the live environment.
  """
  @spec preflight(module(), keyword()) :: :ok | {:error, [Preflight.Failure.t()]}
  defdelegate preflight(stack_module, opts \\ []), to: Preflight, as: :run

  @doc """
  Same as `preflight/2`, raising `AshInfra.PreflightError` on failure.
  """
  @spec preflight!(module(), keyword()) :: :ok
  defdelegate preflight!(stack_module, opts \\ []), to: Preflight, as: :run!

  @doc """
  Resolves a runtime `%AshInfra.Bucket.Handle{}` for `bucket_name`.
  """
  @spec bucket(module(), atom()) :: AshInfra.Bucket.Handle.t()
  defdelegate bucket(stack_module, bucket_name), to: Runtime

  @doc """
  Resolves a runtime `%AshInfra.Email.Handle{}` for `email_name`.
  """
  @spec email(module(), atom()) :: AshInfra.Email.Handle.t()
  defdelegate email(stack_module, email_name), to: Runtime

  @doc """
  Resolves a secret value at runtime without printing secret values in errors.
  """
  @spec secret(module(), atom(), keyword()) ::
          {:ok, String.t()} | {:error, AshInfra.SecretError.t()}
  defdelegate secret(stack_module, secret_name, opts \\ []), to: Runtime

  @doc """
  Resolves a secret value at runtime or raises `AshInfra.SecretError` with Ash provenance.
  """
  @spec secret!(module(), atom(), keyword()) :: String.t()
  defdelegate secret!(stack_module, secret_name, opts \\ []), to: Runtime

  @doc """
  Encodes the derived spec as a deterministic, zero-secret JSON string.
  """
  @spec manifest_json(Spec.t() | module(), keyword()) :: String.t()
  defdelegate manifest_json(spec_or_stack, opts \\ []), to: Manifest, as: :to_json
end
