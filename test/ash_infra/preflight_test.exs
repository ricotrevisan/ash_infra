defmodule AshInfra.PreflightTest do
  use ExUnit.Case, async: false

  alias AshInfra.Bucket.Memory
  alias AshInfra.Email.Memory, as: EmailMemory
  alias AshInfra.{PreflightError}

  setup do
    original = Application.get_env(:ash_infra, TestApp.Infra)

    Application.put_env(:ash_infra, TestApp.Infra,
      stage: :test,
      buckets: %{uploads: {Memory, %{}}},
      emails: %{mail: {EmailMemory, %{}}}
    )

    on_exit(fn ->
      if original do
        Application.put_env(:ash_infra, TestApp.Infra, original)
      else
        Application.delete_env(:ash_infra, TestApp.Infra)
      end
    end)

    :ok
  end

  test "preflight!/2 passes when secrets, runtime bindings, and live probes all succeed" do
    env = %{
      "DATABASE_URL" => "postgres://postgres:postgres@127.0.0.1:5432/test_db",
      "STRIPE_SECRET_KEY" => "sk_test_123456"
    }

    assert :ok =
             AshInfra.preflight!(TestApp.Infra,
               env_fetcher: &Map.get(env, &1),
               db_probe: fn _pg -> {:ok, %{extensions: [:citext, :"uuid-ossp", :pg_trgm]}} end,
               bucket_probe: fn _req, _handle -> :ok end,
               email_probe: fn _req, _handle -> :ok end
             )
  end

  test "preflight!/2 reports Ash-attributed Postgres extension failure when :citext is missing" do
    env = %{
      "DATABASE_URL" => "postgres://postgres:postgres@127.0.0.1:5432/test_db",
      "STRIPE_SECRET_KEY" => "sk_test_123456"
    }

    error =
      assert_raise PreflightError, fn ->
        AshInfra.preflight!(TestApp.Infra,
          env_fetcher: &Map.get(env, &1),
          db_probe: fn _pg -> {:ok, %{extensions: [:"uuid-ossp", :pg_trgm]}} end
        )
      end

    assert error.message =~ "Missing Postgres extension :citext"
    assert error.message =~ "TestApp.Accounts.User"
    assert error.message =~ "AshInfra.Intent.AshExtensions"
  end

  test "preflight!/2 reports missing required secrets with Ash resource provenance and zero secret echo" do
    sentinel = "NEVER_ECHO_THIS_SECRET_VALUE"
    env = %{"DATABASE_URL" => sentinel}

    error =
      assert_raise PreflightError, fn ->
        AshInfra.preflight!(TestApp.Infra, env_fetcher: &Map.get(env, &1))
      end

    assert error.message =~ "Missing required secret :stripe_secret_key"
    assert error.message =~ "STRIPE_SECRET_KEY"
    assert error.message =~ "TestApp.Billing.Invoice"
    refute error.message =~ sentinel
  end

  test "preflight/2 reports missing runtime bindings and failed probes" do
    Application.put_env(:ash_infra, TestApp.Infra, stage: :prod, buckets: %{}, emails: %{})

    env = %{
      "DATABASE_URL" => "postgres://localhost/db",
      "STRIPE_SECRET_KEY" => "sk_live_mock"
    }

    assert {:error, failures} =
             AshInfra.preflight(TestApp.Infra,
               env_fetcher: &Map.get(env, &1),
               db_probe: fn _pg -> {:error, :econnrefused} end
             )

    kinds = Enum.map(failures, & &1.kind) |> Enum.sort()
    assert kinds == [:bucket, :email, :postgres]
  end
end
