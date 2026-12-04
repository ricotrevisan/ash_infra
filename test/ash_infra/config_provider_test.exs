defmodule AshInfra.ConfigProviderTest do
  use ExUnit.Case, async: true

  alias AshInfra.Bucket.{LocalFS, Memory, S3Config}
  alias AshInfra.ConfigProvider
  alias AshInfra.Email.{CloudflareHTTPS, LocalLog}
  alias AshInfra.Email.Memory, as: EmailMemory

  test "simulates OTP release boot across :preview and :prod stages without recompilation" do
    # Preview boot
    preview_env = %{
      "ASH_INFRA_STAGE" => "preview",
      "ASH_INFRA_NAMESPACE" => "pr-42",
      "ASH_INFRA_BUCKET_UPLOADS" => "myapp-preview-pr42-uploads",
      "EMAIL_DOMAIN" => "preview.mail.example.com"
    }

    preview_opts =
      ConfigProvider.init(
        stack: TestApp.Infra,
        env_fetcher: &Map.get(preview_env, &1)
      )

    preview_config = ConfigProvider.load([], preview_opts)
    preview_stack = get_in(preview_config, [:ash_infra, TestApp.Infra])

    assert preview_stack[:stage] == :preview

    assert {S3Config, %{bucket: "myapp-preview-pr42-uploads", prefix: "pr-42/"}} =
             preview_stack[:buckets][:uploads]

    assert {CloudflareHTTPS, %{domain: "preview.mail.example.com"}} =
             preview_stack[:emails][:mail]

    # Prod boot using the exact same compiled stack module
    prod_env = %{
      "ASH_INFRA_STAGE" => "prod",
      "ASH_INFRA_BUCKET_UPLOADS" => "myapp-prod-uploads"
    }

    prod_opts =
      ConfigProvider.init(
        stack: TestApp.Infra,
        env_fetcher: &Map.get(prod_env, &1)
      )

    prod_config = ConfigProvider.load([], prod_opts)
    prod_stack = get_in(prod_config, [:ash_infra, TestApp.Infra])

    assert prod_stack[:stage] == :prod
    assert {S3Config, %{bucket: "myapp-prod-uploads"}} = prod_stack[:buckets][:uploads]
    assert {CloudflareHTTPS, %{domain: "mail.example.com"}} = prod_stack[:emails][:mail]
  end

  test "loads :dev (LocalFS / S3Config when S3_ENDPOINT present) and :test (Memory) stages" do
    test_opts =
      ConfigProvider.init(stack: TestApp.Infra, stage: :test, env_fetcher: fn _ -> nil end)

    test_stack = ConfigProvider.load([], test_opts) |> get_in([:ash_infra, TestApp.Infra])

    assert test_stack[:stage] == :test
    assert {Memory, _} = test_stack[:buckets][:uploads]
    assert {EmailMemory, _} = test_stack[:emails][:mail]

    dev_opts =
      ConfigProvider.init(stack: TestApp.Infra, stage: :dev, env_fetcher: fn _ -> nil end)

    dev_stack = ConfigProvider.load([], dev_opts) |> get_in([:ash_infra, TestApp.Infra])

    assert dev_stack[:stage] == :dev
    assert {LocalFS, %{root: root}} = dev_stack[:buckets][:uploads]
    assert String.ends_with?(root, "uploads")
    assert {LocalLog, _} = dev_stack[:emails][:mail]

    rustfs_env = %{"S3_ENDPOINT" => "http://127.0.0.1:9000", "ASH_INFRA_NAMESPACE" => "wt-a"}

    rustfs_opts =
      ConfigProvider.init(
        stack: TestApp.Infra,
        stage: :dev,
        env_fetcher: &Map.get(rustfs_env, &1)
      )

    rustfs_stack = ConfigProvider.load([], rustfs_opts) |> get_in([:ash_infra, TestApp.Infra])
    assert {S3Config, %{force_path_style: true}} = rustfs_stack[:buckets][:uploads]
  end

  test "preserves explicit runtime.exs bindings and adapter options when deep-merging defaults (S1)" do
    custom_transport = fn _cfg, _op, _args -> :ok end
    custom_http_client = fn _req -> {:ok, %{status: 200}} end
    custom_secret_fetcher = fn _key -> "from_vault" end

    existing_config = [
      ash_infra: [
        {TestApp.Infra,
         [
           secret_fetcher: custom_secret_fetcher,
           buckets: %{
             uploads: {S3Config, %{transport: custom_transport}}
           },
           emails: %{
             mail: {CloudflareHTTPS, %{http_client: custom_http_client}}
           }
         ]}
      ]
    ]

    prod_env = %{
      "ASH_INFRA_STAGE" => "prod",
      "ASH_INFRA_BUCKET_UPLOADS" => "myapp-prod-uploads"
    }

    opts = ConfigProvider.init(stack: TestApp.Infra, env_fetcher: &Map.get(prod_env, &1))
    merged = ConfigProvider.load(existing_config, opts)
    stack_cfg = get_in(merged, [:ash_infra, TestApp.Infra])

    assert stack_cfg[:secret_fetcher] == custom_secret_fetcher

    assert {S3Config,
            %{
              bucket: "myapp-prod-uploads",
              transport: ^custom_transport,
              endpoint_env: "S3_ENDPOINT"
            }} =
             stack_cfg[:buckets][:uploads]

    assert {CloudflareHTTPS, %{domain: "mail.example.com", http_client: ^custom_http_client}} =
             stack_cfg[:emails][:mail]
  end

  test "preserves nested config[:ash_infra][:stacks][stack] bindings and :secret_fetcher (S1)" do
    custom_transport = fn _cfg, _op, _args -> :ok end
    custom_http_client = fn _req -> {:ok, %{status: 200}} end
    custom_secret_fetcher = fn _key -> "from_nested_vault" end

    existing_config = [
      ash_infra: [
        stacks: %{
          TestApp.Infra => [
            secret_fetcher: custom_secret_fetcher,
            buckets: %{uploads: %{transport: custom_transport}},
            emails: %{mail: %{http_client: custom_http_client}}
          ]
        }
      ]
    ]

    prod_env = %{
      "ASH_INFRA_STAGE" => "prod",
      "ASH_INFRA_BUCKET_UPLOADS" => "myapp-prod-uploads"
    }

    opts = ConfigProvider.init(stack: TestApp.Infra, env_fetcher: &Map.get(prod_env, &1))
    merged = ConfigProvider.load(existing_config, opts)
    stack_cfg = get_in(merged, [:ash_infra, TestApp.Infra])

    assert stack_cfg[:secret_fetcher] == custom_secret_fetcher

    assert {S3Config, %{bucket: "myapp-prod-uploads", transport: ^custom_transport}} =
             stack_cfg[:buckets][:uploads]

    assert {CloudflareHTTPS, %{domain: "mail.example.com", http_client: ^custom_http_client}} =
             stack_cfg[:emails][:mail]
  end

  test "merges options-only [http_client: ...] into stage-selected adapter without overriding :test (S14)" do
    custom_http_client = fn _req -> {:ok, %{status: 200}} end

    existing_config = [
      ash_infra: [
        {TestApp.Infra, [emails: %{mail: [http_client: custom_http_client]}]}
      ]
    ]

    # :test keeps Email.Memory while preserving :http_client option
    test_opts =
      ConfigProvider.init(stack: TestApp.Infra, stage: :test, env_fetcher: fn _ -> nil end)

    test_stack =
      ConfigProvider.load(existing_config, test_opts) |> get_in([:ash_infra, TestApp.Infra])

    assert {EmailMemory, %{http_client: ^custom_http_client}} = test_stack[:emails][:mail]

    # :prod keeps CloudflareHTTPS while preserving :http_client option
    prod_opts =
      ConfigProvider.init(stack: TestApp.Infra, stage: :prod, env_fetcher: fn _ -> nil end)

    prod_stack =
      ConfigProvider.load(existing_config, prod_opts) |> get_in([:ash_infra, TestApp.Infra])

    assert {CloudflareHTTPS, %{domain: "mail.example.com", http_client: ^custom_http_client}} =
             prod_stack[:emails][:mail]
  end

  test "rejects invalid stage values" do
    opts = ConfigProvider.init(stack: TestApp.Infra, stage: "bogus", env_fetcher: fn _ -> nil end)

    assert_raise ArgumentError, ~r/Invalid AshInfra stage/, fn ->
      ConfigProvider.load([], opts)
    end
  end
end
