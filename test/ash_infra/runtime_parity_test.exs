defmodule AshInfra.RuntimeParityTest do
  use ExUnit.Case, async: false

  alias AshInfra.Bucket.{LocalFS, Memory, S3Config}
  alias AshInfra.Email.{CloudflareHTTPS, LocalLog}
  alias AshInfra.Email.Memory, as: EmailMemory

  setup do
    original = Application.get_env(:ash_infra, TestApp.Infra)

    on_exit(fn ->
      if original do
        Application.put_env(:ash_infra, TestApp.Infra, original)
      else
        Application.delete_env(:ash_infra, TestApp.Infra)
      end
    end)

    :ok
  end

  test "Ash.Resource action runs identically under :memory and :local_fs via runtime config switching (no recompilation)" do
    tmp_dir =
      Path.join(System.tmp_dir!(), "ash_infra_parity_#{System.unique_integer([:positive])}")

    File.mkdir_p!(tmp_dir)
    on_exit(fn -> File.rm_rf!(tmp_dir) end)

    # 1. Run under :memory adapters
    {:ok, bucket_store} = Memory.start_link()
    {:ok, email_store} = EmailMemory.start_link()

    Application.put_env(:ash_infra, TestApp.Infra,
      stage: :test,
      buckets: %{uploads: {Memory, %{store: bucket_store}}},
      emails: %{mail: {EmailMemory, %{store: email_store, pid: self()}}}
    )

    mem_result =
      TestApp.Billing.Invoice
      |> Ash.ActionInput.for_action(:issue_receipt, %{
        stack: TestApp.Infra,
        invoice_number: "INV-1001",
        customer_email: "alice@example.com",
        body: "Total: $42.00"
      })
      |> Ash.run_action!()

    assert mem_result.key == "receipts/INV-1001.txt"
    assert mem_result.stored == "Total: $42.00"
    assert mem_result.listed == ["receipts/INV-1001.txt"]
    assert mem_result.adapter == Memory
    assert mem_result.email_adapter == EmailMemory

    assert_receive {:ash_infra_email, :mail, %AshInfra.Email.Message{to: "alice@example.com"}}
    assert [%{subject: "Receipt INV-1001"}] = EmailMemory.sent(email_store)

    # 2. Switch runtime config to :local_fs + :local_log — ZERO recompilation
    fs_root = Path.join(tmp_dir, "uploads")
    email_log = Path.join(tmp_dir, "emails.jsonl")

    Application.put_env(:ash_infra, TestApp.Infra,
      stage: :dev,
      buckets: %{uploads: {LocalFS, %{root: fs_root}}},
      emails: %{mail: {LocalLog, %{log_path: email_log, quiet: true}}}
    )

    fs_result =
      TestApp.Billing.Invoice
      |> Ash.ActionInput.for_action(:issue_receipt, %{
        stack: TestApp.Infra,
        invoice_number: "INV-1001",
        customer_email: "alice@example.com",
        body: "Total: $42.00"
      })
      |> Ash.run_action!()

    assert fs_result.key == mem_result.key
    assert fs_result.stored == mem_result.stored
    assert fs_result.listed == mem_result.listed
    assert fs_result.adapter == LocalFS
    assert fs_result.email_adapter == LocalLog

    # Verify disk persistence
    assert File.read!(Path.join(fs_root, "receipts/INV-1001.txt")) == "Total: $42.00"
    assert File.read!(email_log) =~ "Receipt INV-1001"
  end

  test "LocalFS rejects path traversal attempts" do
    tmp_dir = Path.join(System.tmp_dir!(), "ash_infra_fs_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp_dir)
    on_exit(fn -> File.rm_rf!(tmp_dir) end)

    assert {:error, :invalid_key} = LocalFS.put(%{root: tmp_dir}, "../escape.txt", "nope", [])
    assert {:error, :invalid_key} = LocalFS.get(%{root: tmp_dir}, "/etc/passwd")
    assert {:error, :not_found} = LocalFS.get(%{root: tmp_dir}, "missing.txt")
  end

  test "Memory bucket isolates concurrent processes by default" do
    parent_handle = %AshInfra.Bucket.Handle{
      name: :uploads,
      adapter: Memory,
      config: %{name: :uploads}
    }

    assert :ok = AshInfra.Bucket.put(parent_handle, "k1", "parent")

    task =
      Task.async(fn ->
        assert {:error, :not_found} = AshInfra.Bucket.get(parent_handle, "k1")
        assert :ok = AshInfra.Bucket.put(parent_handle, "k1", "child")
        AshInfra.Bucket.get(parent_handle, "k1")
      end)

    assert {:ok, "child"} = Task.await(task)
    assert {:ok, "parent"} = AshInfra.Bucket.get(parent_handle, "k1")
  end

  test "S3Config resolves runtime config from env and CloudflareHTTPS builds port-443 HTTPS payload" do
    env = %{
      "ASH_INFRA_BUCKET_UPLOADS" => "myapp-prod-uploads",
      "S3_ENDPOINT" => "https://acct.r2.cloudflarestorage.com",
      "S3_REGION" => "auto",
      "S3_ACCESS_KEY_ID" => "r2-key-id",
      "S3_SECRET_ACCESS_KEY" => "r2-secret",
      "CLOUDFLARE_ACCOUNT_ID" => "cf-acct-999",
      "CLOUDFLARE_API_TOKEN" => "cf-token-xyz"
    }

    fetcher = &Map.get(env, &1)

    assert {:ok, %S3Config{} = s3} =
             S3Config.resolve(%{bucket_env: "ASH_INFRA_BUCKET_UPLOADS"}, env_fetcher: fetcher)

    assert s3.bucket == "myapp-prod-uploads"
    assert s3.endpoint == "https://acct.r2.cloudflarestorage.com"
    assert s3.region == "auto"

    test_pid = self()

    http_client = fn req ->
      send(test_pid, {:cf_request, req})
      {:ok, %{status: 200}}
    end

    assert {:ok, %{status: 200}} =
             CloudflareHTTPS.deliver(
               %{
                 domain: "mail.example.com",
                 from: "billing@mail.example.com",
                 env_fetcher: fetcher,
                 http_client: http_client
               },
               AshInfra.Email.Message.new(
                 to: "bob@example.com",
                 subject: "Hello",
                 text: "World"
               )
             )

    assert_receive {:cf_request, %CloudflareHTTPS.Request{} = req}

    assert req.url ==
             "https://api.cloudflare.com/client/v4/accounts/cf-acct-999/email/sending/send"

    assert req.payload["from"] == "billing@mail.example.com"
    assert req.payload["to"] == ["bob@example.com"]

    # S2: deliver/2 returns error when no :http_client is configured, while build_request/3 works
    msg = AshInfra.Email.Message.new(to: "bob@example.com", subject: "Hello", text: "World")

    assert {:ok, %CloudflareHTTPS.Request{}} =
             CloudflareHTTPS.build_request(%{domain: "mail.example.com"}, msg,
               env_fetcher: fetcher
             )

    assert {:error, :http_client_not_configured} =
             CloudflareHTTPS.deliver(%{domain: "mail.example.com", env_fetcher: fetcher}, msg)
  end

  test "AshInfra.secret!/3 raises provenance-aware AshInfra.SecretError when missing" do
    assert_raise AshInfra.SecretError, ~r/STRIPE_SECRET_KEY.*TestApp\.Billing\.Invoice/s, fn ->
      AshInfra.secret!(TestApp.Infra, :stripe_secret_key, env_fetcher: fn _ -> nil end)
    end
  end
end
