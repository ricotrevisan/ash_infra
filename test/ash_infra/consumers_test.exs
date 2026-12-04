defmodule AshInfra.ConsumersTest do
  use ExUnit.Case, async: true

  alias AshInfra.Consumers.{Local, OpenTofu}

  describe "AshInfra.Consumers.Local (worktrees & CI partitions)" do
    test "two parallel worktrees and two CI partitions produce zero colliding DBs, buckets, or ports" do
      wt_a = Local.generate(TestApp.Infra, namespace: "wt-feature-billing")
      wt_b = Local.generate(TestApp.Infra, namespace: "wt-feature-auth")
      ci_p1 = Local.generate(TestApp.Infra, namespace: "ci-main", partition: 1)
      ci_p2 = Local.generate(TestApp.Infra, namespace: "ci-main", partition: 2)

      envs = [wt_a, wt_b, ci_p1, ci_p2]

      # Zero DB name collisions
      db_names = Enum.map(envs, & &1.databases[:db])
      assert length(Enum.uniq(db_names)) == 4

      # Zero S3/RustFS bucket name collisions
      bucket_names = Enum.map(envs, & &1.buckets[:uploads])
      assert length(Enum.uniq(bucket_names)) == 4

      # Zero port collisions
      ports = Enum.map(envs, & &1.port)
      assert length(Enum.uniq(ports)) == 4

      # Stage defaults cleanly
      assert wt_a.stage == "dev"
      assert ci_p1.stage == "test"

      # Deterministic across repeated calls
      assert wt_a == Local.generate(TestApp.Infra, namespace: "wt-feature-billing")

      # Shell & dotenv formatting
      shell_out = Local.format_shell(wt_a)
      assert shell_out =~ "export PORT=\"#{wt_a.port}\""
      assert shell_out =~ "export PHX_HOST=\"wt-feature-billing.localhost\""
      assert shell_out =~ "export PHX_URL_SCHEME=\"https\""

      assert shell_out =~
               "export DATABASE_URL=\"postgres://postgres:postgres@127.0.0.1:5432/#{wt_a.databases[:db]}\""

      assert shell_out =~ "export ASH_INFRA_BUCKET_UPLOADS=\"#{wt_a.buckets[:uploads]}\""

      dotenv_out = Local.format_dotenv(ci_p1)
      assert dotenv_out =~ "ASH_INFRA_STAGE=test\n"
      assert dotenv_out =~ "DATABASE_URL=postgres://"
    end

    test "explicit :port overrides the deterministic hashed default port (S9)" do
      env = Local.generate(TestApp.Infra, namespace: "wt-explicit-port", port: 4040)
      assert env.port == 4040
      assert Local.format_shell(env) =~ ~s(export PORT="4040")

      assert_raise ArgumentError, ~r/Invalid :port/, fn ->
        Local.generate(TestApp.Infra, namespace: "wt-bad-port", port: 0)
      end
    end

    test "long namespaces stay within PostgreSQL/S3 63-char identifier limit without colliding" do
      long_prefix = String.duplicate("very-long-worktree-branch-name-", 3)
      env1 = Local.generate(TestApp.Infra, namespace: long_prefix <> "one")
      env2 = Local.generate(TestApp.Infra, namespace: long_prefix <> "two")

      assert byte_size(env1.databases[:db]) <= 63
      assert byte_size(env2.databases[:db]) <= 63
      assert env1.databases[:db] != env2.databases[:db]

      assert byte_size(env1.buckets[:uploads]) <= 63
      assert byte_size(env2.buckets[:uploads]) <= 63
      assert env1.buckets[:uploads] != env2.buckets[:uploads]
    end
  end

  describe "AshInfra.Consumers.OpenTofu" do
    test "emits deterministic, zero-state HCL with operational variables and Ash provenance comments" do
      files1 = OpenTofu.emit(TestApp.Infra)
      files2 = OpenTofu.emit(TestApp.Infra)

      assert files1 == files2

      assert Map.keys(files1) |> Enum.sort() == [
               "ash_infra.auto.tfvars.json",
               "main.tf",
               "outputs.tf",
               "variables.tf"
             ]

      # Operational knobs kept explicitly in variables.tf
      vars_tf = files1["variables.tf"]
      assert vars_tf =~ ~s(variable "environment")
      assert vars_tf =~ ~s(variable "region")
      assert vars_tf =~ ~s(variable "vpc_cidr")
      assert vars_tf =~ ~s(variable "cloudflare_account_id")
      assert vars_tf =~ ~s(variable "postgres_instance_size")
      assert vars_tf =~ ~s(variable "postgres_ha_enabled")
      assert vars_tf =~ ~s(variable "postgres_storage_gb")

      # Derived capabilities + provider requirements + v5 Cloudflare DNS + provenance in main.tf (S4)
      main_tf = files1["main.tf"]
      assert main_tf =~ "terraform {"
      assert main_tf =~ "required_providers {"
      assert main_tf =~ ~s(source  = "cloudflare/cloudflare")
      assert main_tf =~ ~s(version = "~> 5.0")
      assert main_tf =~ ~s(source  = "cyrilgdn/postgresql")
      assert main_tf =~ ~s(version = "~> 1.25")
      assert main_tf =~ ~s(resource "cloudflare_r2_bucket" "uploads")
      assert main_tf =~ ~s(resource "postgresql_extension" "db_citext")
      assert main_tf =~ ~s(resource "postgresql_extension" "db_uuid_ossp")
      assert main_tf =~ ~s(resource "postgresql_extension" "db_pg_trgm")
      assert main_tf =~ ~s(resource "cloudflare_dns_record" "email_spf_mail")
      refute main_tf =~ ~s(resource "cloudflare_record")
      assert main_tf =~ "zone_id = var.cloudflare_zone_id"
      assert main_tf =~ "ttl     = 300"
      assert main_tf =~ ~s(content = "v=spf1 include:_spf.mx.cloudflare.net ~all")
      assert main_tf =~ "TestApp.Accounts.User"
      assert main_tf =~ "TestApp.Billing.Invoice"
      assert main_tf =~ ~s("STRIPE_SECRET_KEY")

      # Outputs expose runtime wiring with zero secrets
      outputs_tf = files1["outputs.tf"]
      assert outputs_tf =~ ~s(output "runtime_bucket_env")
      assert outputs_tf =~ ~s("ASH_INFRA_BUCKET_UPLOADS")
      assert outputs_tf =~ ~s(output "required_secret_env_vars")

      # Valid deterministic JSON tfvars
      tfvars = Jason.decode!(files1["ash_infra.auto.tfvars.json"])
      assert tfvars["ash_infra_spec"]["schema_version"] == 1
    end
  end
end
