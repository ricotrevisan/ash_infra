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

  test "preflight rejects CloudflareHTTPS email binding when :http_client is missing (S2)" do
    Application.put_env(:ash_infra, TestApp.Infra,
      stage: :prod,
      buckets: %{uploads: {Memory, %{}}},
      emails: %{
        mail:
          {AshInfra.Email.CloudflareHTTPS,
           %{domain: "mail.example.com", account_id: "acct_1", api_token: "tok_1"}}
      }
    )

    env = %{
      "DATABASE_URL" => "postgres://localhost/db",
      "STRIPE_SECRET_KEY" => "sk_live_mock"
    }

    assert {:error, [failure]} =
             AshInfra.preflight(TestApp.Infra, env_fetcher: &Map.get(env, &1))

    assert failure.kind == :email
    assert failure.message =~ ":http_client"
  end

  test "preflight checks secrets via stack's configured :secret_fetcher when :env_fetcher is omitted (S6)" do
    vault = %{
      "DATABASE_URL" => "postgres://localhost/from_vault",
      "STRIPE_SECRET_KEY" => "sk_from_vault"
    }

    Application.put_env(:ash_infra, TestApp.Infra,
      stage: :test,
      secret_fetcher: &Map.get(vault, &1),
      buckets: %{uploads: {Memory, %{}}},
      emails: %{mail: {EmailMemory, %{}}}
    )

    assert :ok = AshInfra.preflight!(TestApp.Infra)
  end

  test "preflight sanitizes arbitrary probe error terms so embedded secrets never leak (S8)" do
    sentinel = "SECRET_PROBE_CREDENTIAL_998877"

    env = %{
      "DATABASE_URL" => "postgres://localhost/db",
      "STRIPE_SECRET_KEY" => "sk_test_123"
    }

    error =
      assert_raise PreflightError, fn ->
        AshInfra.preflight!(TestApp.Infra,
          env_fetcher: &Map.get(env, &1),
          db_probe: fn _pg ->
            {:error, "connection failed for postgres://admin:#{sentinel}@db.internal:5432/prod"}
          end,
          bucket_probe: fn _req, _handle ->
            {:error, %RuntimeError{message: "Authorization: Bearer #{sentinel}"}}
          end,
          email_probe: fn _req, _handle ->
            {:error, {:http_status, 503}}
          end
        )
      end

    refute error.message =~ sentinel

    Enum.each(error.failures, fn failure ->
      refute failure.message =~ sentinel
    end)

    assert error.message =~ "probe error (details redacted)"
    assert error.message =~ "RuntimeError (details redacted)"
    assert error.message =~ "HTTP status 503"
    assert error.message =~ "TestApp.Billing.Invoice"
  end

  test "preflight catches and sanitizes ArgumentError raised inside db, bucket, and email probes (S8)" do
    sentinel = "RAISED_PROBE_SECRET_445566"

    env = %{
      "DATABASE_URL" => "postgres://localhost/db",
      "STRIPE_SECRET_KEY" => "sk_test_123"
    }

    error =
      assert_raise PreflightError, fn ->
        AshInfra.preflight!(TestApp.Infra,
          env_fetcher: &Map.get(env, &1),
          db_probe: fn _pg ->
            raise ArgumentError, "bad db url postgres://u:#{sentinel}@host/db"
          end,
          bucket_probe: fn _req, _handle ->
            raise ArgumentError, "bucket signing failed with #{sentinel}"
          end,
          email_probe: fn _req, _handle ->
            raise ArgumentError, "Bearer #{sentinel}"
          end
        )
      end

    assert length(error.failures) == 3
    assert Enum.sort(Enum.map(error.failures, & &1.kind)) == [:bucket, :email, :postgres]
    refute error.message =~ sentinel

    Enum.each(error.failures, fn failure ->
      refute failure.message =~ sentinel
      assert failure.message =~ "probe raised ArgumentError (details redacted)"
    end)
  end

  test "preflight and CloudflareHTTPS.deliver/2 share identical adapter env lookup when stack uses custom :secret_fetcher (S11)" do
    # Declared secrets come ONLY from the stack's :secret_fetcher
    declared_secrets = %{
      "DATABASE_URL" => "postgres://localhost/db",
      "STRIPE_SECRET_KEY" => "sk_from_secret_fetcher"
    }

    # Adapter credentials live in adapter's :env_fetcher (or OS env), NOT in :secret_fetcher
    adapter_env = %{
      "CLOUDFLARE_ACCOUNT_ID" => "acct_adapter_env",
      "CLOUDFLARE_API_TOKEN" => "tok_adapter_env",
      "ASH_INFRA_BUCKET_UPLOADS" => "bucket_from_adapter_env",
      "S3_ACCESS_KEY_ID" => "ak_adapter_env",
      "S3_SECRET_ACCESS_KEY" => "sk_adapter_env"
    }

    test_pid = self()

    http_client = fn req ->
      send(test_pid, {:delivered, req})
      {:ok, %{status: 200}}
    end

    Application.put_env(:ash_infra, TestApp.Infra,
      stage: :prod,
      secret_fetcher: &Map.get(declared_secrets, &1),
      buckets: %{
        uploads:
          {AshInfra.Bucket.S3Config,
           %{
             bucket_env: "ASH_INFRA_BUCKET_UPLOADS",
             require_credentials: true,
             env_fetcher: &Map.get(adapter_env, &1)
           }}
      },
      emails: %{
        mail:
          {AshInfra.Email.CloudflareHTTPS,
           %{
             domain: "mail.example.com",
             http_client: http_client,
             env_fetcher: &Map.get(adapter_env, &1)
           }}
      }
    )

    assert :ok = AshInfra.preflight!(TestApp.Infra)

    email_handle = AshInfra.email(TestApp.Infra, :mail)

    assert {:ok, %{status: 200}} =
             AshInfra.Email.deliver(email_handle, %{
               to: "user@example.com",
               subject: "Parity",
               text: "Works!"
             })

    assert_receive {:delivered, %AshInfra.Email.CloudflareHTTPS.Request{url: url}}
    assert url =~ "/accounts/acct_adapter_env/email/sending/send"
  end

  test "preflight catches and redacts exceptions raised inside adapter validate_config/2 (S13)" do
    defmodule RaisingBucketAdapter do
      @behaviour AshInfra.Bucket
      @impl true
      def put(_, _, _, _), do: :ok
      @impl true
      def get(_, _), do: {:error, :not_found}
      @impl true
      def delete(_, _), do: :ok
      @impl true
      def list(_, _), do: {:ok, []}
      @impl true
      def validate_config(cfg, _opts) do
        raise ArgumentError, "invalid bucket secret: #{cfg.sentinel}"
      end
    end

    defmodule RaisingEmailAdapter do
      @behaviour AshInfra.Email
      @impl true
      def deliver(_, _), do: {:ok, :sent}
      @impl true
      def validate_config(cfg, _opts) do
        raise ArgumentError, "invalid email secret: #{cfg.sentinel}"
      end
    end

    sentinel = "VALIDATOR_SECRET_SENTINEL_776655"

    Application.put_env(:ash_infra, TestApp.Infra,
      stage: :prod,
      buckets: %{uploads: {RaisingBucketAdapter, %{sentinel: sentinel}}},
      emails: %{mail: {RaisingEmailAdapter, %{sentinel: sentinel}}}
    )

    env = %{
      "DATABASE_URL" => "postgres://localhost/db",
      "STRIPE_SECRET_KEY" => "sk_test_123"
    }

    assert {:error, failures} =
             AshInfra.preflight(TestApp.Infra, env_fetcher: &Map.get(env, &1))

    assert length(failures) == 2
    assert Enum.sort(Enum.map(failures, & &1.kind)) == [:bucket, :email]

    Enum.each(failures, fn failure ->
      refute failure.message =~ sentinel
      assert failure.message =~ "validator raised ArgumentError (details redacted)"
    end)
  end
end
