defmodule AshInfra.ManifestAndRedactionTest do
  use ExUnit.Case, async: true

  alias AshInfra.Bucket.S3Config
  alias AshInfra.Consumers.OpenTofu
  alias AshInfra.Email.CloudflareHTTPS
  alias AshInfra.{Manifest, Preflight}

  @sentinel "SUPER_SECRET_SENTINEL_9f8e7d6c5b4a_DO_NOT_LEAK"

  test "Manifest.to_json/1 emits deterministic, sorted, versioned JSON" do
    json1 = Manifest.to_json(TestApp.Infra)
    json2 = Manifest.to_json(TestApp.Infra)

    assert json1 == json2

    decoded = Jason.decode!(json1)
    assert decoded["schema_version"] == 1
    assert decoded["stack"] == "TestApp.Infra"
    assert decoded["app"] == "web"
    assert Enum.map(decoded["buckets"], & &1["name"]) == ["uploads"]
    assert Enum.map(decoded["secrets"], & &1["name"]) == ["database_url", "stripe_secret_key"]

    # Confirm keys appear in sorted lexicographical order
    top_keys = Regex.scan(~r/^  "([^"]+)":/m, json1) |> Enum.map(&Enum.at(&1, 1))
    assert top_keys == Enum.sort(top_keys)
  end

  test "sentinel secret value never leaks into JSON manifest, OpenTofu output, inspect report, or errors" do
    env = %{
      "STRIPE_SECRET_KEY" => @sentinel,
      "DATABASE_URL" => "postgres://user:#{@sentinel}@db.internal:5432/prod",
      "CLOUDFLARE_API_TOKEN" => @sentinel,
      "S3_SECRET_ACCESS_KEY" => @sentinel
    }

    env_fetcher = &Map.get(env, &1)

    # Confirm runtime secret fetch actually returns the sentinel
    assert @sentinel ==
             AshInfra.secret!(TestApp.Infra, :stripe_secret_key, env_fetcher: env_fetcher)

    # 1. JSON manifest
    manifest_json = Manifest.to_json(TestApp.Infra)
    refute String.contains?(manifest_json, @sentinel)

    # 2. OpenTofu output (all files)
    tf_files = OpenTofu.emit(TestApp.Infra)

    Enum.each(tf_files, fn {_name, content} ->
      refute String.contains?(content, @sentinel)
    end)

    # 3. Inspect report
    refute String.contains?(AshInfra.Inspect.format(TestApp.Infra), @sentinel)

    # 4. Preflight failure when one secret is present (sentinel) and another is missing
    partial_env = %{"STRIPE_SECRET_KEY" => @sentinel}

    {:error, failures} =
      Preflight.run(TestApp.Infra, env_fetcher: &Map.get(partial_env, &1))

    Enum.each(failures, fn failure ->
      refute String.contains?(failure.message, @sentinel)
    end)

    # 5. Inspecting S3Config and CloudflareHTTPS.Request redacts secrets
    {:ok, s3} =
      S3Config.resolve(
        %{bucket: "prod-uploads", secret_access_key: @sentinel, access_key_id: "AKIA_TEST"},
        env_fetcher: env_fetcher
      )

    refute String.contains?(inspect(s3), @sentinel)

    {:ok, req} =
      CloudflareHTTPS.build_request(
        %{domain: "mail.example.com", account_id: "acct_123", api_token: @sentinel},
        AshInfra.Email.Message.new(to: "a@b.com", subject: "Hi", text: "Hello"),
        env_fetcher: env_fetcher
      )

    refute String.contains?(inspect(req), @sentinel)
  end

  test "recursively catches and rejects forbidden secret keys in nested maps and list maps (S3)" do
    defmodule NestedSecretIntent do
      @behaviour AshInfra.Intent

      @impl true
      def infra_intent(module) do
        if AshInfra.Stack.Info.stack?(module) do
          [
            AshInfra.Requirement.new(:custom, :webhook, %{
              nested: %{token: "SUPER_SECRET_SENTINEL_9f8e7d6c5b4a_DO_NOT_LEAK"},
              targets: [%{api_key: "SUPER_SECRET_SENTINEL_9f8e7d6c5b4a_DO_NOT_LEAK"}]
            })
          ]
        else
          []
        end
      end
    end

    assert {:error, errors} = AshInfra.verify(TestApp.Infra, intents: [NestedSecretIntent])
    paths = Enum.map(errors, & &1.details.path) |> Enum.sort()
    assert paths == ["nested.token", "targets[0].api_key"]

    Enum.each(errors, fn err ->
      assert err.code == :secret_value_leak
      refute err.message =~ @sentinel
    end)

    spec = AshInfra.spec(TestApp.Infra, intents: [NestedSecretIntent])

    manifest_err =
      assert_raise ArgumentError, ~r/nested\.token/, fn ->
        Manifest.to_json(spec)
      end

    refute Exception.message(manifest_err) =~ @sentinel

    tf_err =
      assert_raise ArgumentError, ~r/targets\[0\]\.api_key/, fn ->
        OpenTofu.emit(spec)
      end

    refute Exception.message(tf_err) =~ @sentinel
  end

  test "rejects nested :api_token without false-positiving valid metadata keys (S3)" do
    defmodule ApiTokenIntent do
      @behaviour AshInfra.Intent

      @impl true
      def infra_intent(module) do
        if AshInfra.Stack.Info.stack?(module) do
          [
            AshInfra.Requirement.new(:custom, :provider_cfg, %{
              token_env: "PROVIDER_TOKEN",
              secret_env: "PROVIDER_SECRET",
              schema_path: ".env.schema",
              auth: %{api_token: "SUPER_SECRET_SENTINEL_9f8e7d6c5b4a_DO_NOT_LEAK"}
            })
          ]
        else
          []
        end
      end
    end

    assert {:error, [err]} = AshInfra.verify(TestApp.Infra, intents: [ApiTokenIntent])
    assert err.code == :secret_value_leak
    assert err.details.path == "auth.api_token"
    refute err.message =~ @sentinel

    spec = AshInfra.spec(TestApp.Infra, intents: [ApiTokenIntent])

    assert_raise ArgumentError, ~r/auth\.api_token/, fn ->
      Manifest.to_json(spec)
    end

    assert_raise ArgumentError, ~r/auth\.api_token/, fn ->
      OpenTofu.emit(spec)
    end
  end

  test "catches forbidden secret keys case-insensitively such as Authorization header (S3)" do
    defmodule UppercaseHeaderIntent do
      @behaviour AshInfra.Intent

      @impl true
      def infra_intent(module) do
        if AshInfra.Stack.Info.stack?(module) do
          [
            AshInfra.Requirement.new(:custom, :webhook_headers, %{
              "headers" => %{
                "Authorization" => "Bearer SUPER_SECRET_SENTINEL_9f8e7d6c5b4a_DO_NOT_LEAK"
              }
            })
          ]
        else
          []
        end
      end
    end

    assert {:error, [err]} = AshInfra.verify(TestApp.Infra, intents: [UppercaseHeaderIntent])
    assert err.code == :secret_value_leak
    assert err.details.path == "headers.Authorization"
    refute err.message =~ @sentinel

    spec = AshInfra.spec(TestApp.Infra, intents: [UppercaseHeaderIntent])

    assert_raise ArgumentError, ~r/headers\.Authorization/, fn ->
      Manifest.to_json(spec)
    end

    assert_raise ArgumentError, ~r/headers\.Authorization/, fn ->
      OpenTofu.emit(spec)
    end
  end
end
