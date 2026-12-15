defmodule AshInfra.MixTasksTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  test "mix ash_infra.check, inspect, emit (json & opentofu), and local.env run cleanly" do
    tmp_dir =
      Path.join(System.tmp_dir!(), "ash_infra_tasks_#{System.unique_integer([:positive])}")

    File.mkdir_p!(tmp_dir)
    on_exit(fn -> File.rm_rf!(tmp_dir) end)

    # 1. mix ash_infra.check
    check_out =
      capture_io(fn ->
        Mix.Task.rerun("ash_infra.check", ["--stack", "TestApp.Infra"])
      end)

    assert check_out =~ "AshInfra check passed for TestApp.Infra"

    # 2. mix ash_infra.inspect
    inspect_out =
      capture_io(fn ->
        Mix.Task.rerun("ash_infra.inspect", ["--stack", "TestApp.Infra"])
      end)

    assert inspect_out =~ "AshInfra Spec (schema v1)"
    assert inspect_out =~ "TestApp.Billing.Invoice"

    # 3. mix ash_infra.emit --format json
    json_path = Path.join(tmp_dir, "ash_infra.json")

    capture_io(fn ->
      Mix.Task.rerun("ash_infra.emit", ["--stack", "TestApp.Infra", "--output", json_path])
    end)

    assert File.exists?(json_path)
    assert Jason.decode!(File.read!(json_path))["schema_version"] == 1

    # 4. mix ash_infra.emit --format opentofu
    tf_dir = Path.join(tmp_dir, "opentofu")

    capture_io(fn ->
      Mix.Task.rerun("ash_infra.emit", [
        "--stack",
        "TestApp.Infra",
        "--format",
        "opentofu",
        "--out",
        tf_dir
      ])
    end)

    assert File.exists?(Path.join(tf_dir, "variables.tf"))
    assert File.exists?(Path.join(tf_dir, "main.tf"))
    assert File.exists?(Path.join(tf_dir, "outputs.tf"))
    assert File.exists?(Path.join(tf_dir, "ash_infra.auto.tfvars.json"))

    # 5. mix ash_infra.local.env
    env_out =
      capture_io(fn ->
        Mix.Task.rerun("ash_infra.local.env", [
          "--stack",
          "TestApp.Infra",
          "--namespace",
          "wt-cli-test"
        ])
      end)

    assert env_out =~ "export PORT="
    assert env_out =~ "export DATABASE_URL="
    assert env_out =~ "export ASH_INFRA_BUCKET_UPLOADS="
  end

  @tag :tmp_dir
  test "emit --check compares the pinned JSON without changing it", %{tmp_dir: dir} do
    on_exit(fn -> File.rm_rf!(dir) end)
    path = Path.join(dir, "contract.json")
    args = ["--stack", "TestApp.Infra", "--output", path, "--check"]
    check = fn -> Mix.Task.rerun("ash_infra.emit", args) end

    assert_raise Mix.Error, ~r/missing/, check
    refute File.exists?(path)
    File.write!(path, "stale")
    assert_raise Mix.Error, ~r/stale/, check
    assert File.read!(path) == "stale"
    :ok = AshInfra.Manifest.write(TestApp.Infra, path)
    assert capture_io(check) =~ "up to date"

    assert_raise Mix.Error, ~r/only supports JSON/, fn ->
      Mix.Task.rerun("ash_infra.emit", args ++ ["--format", "opentofu"])
    end
  end

  test "mix ash_infra.* tasks automatically resolve configured ash_infra_stacks without --stack" do
    orig_stacks = Application.get_env(:ash_infra, :ash_infra_stacks)
    orig_default = Application.get_env(:ash_infra, :default_stack)

    Application.delete_env(:ash_infra, :default_stack)
    Application.put_env(:ash_infra, :ash_infra_stacks, [TestApp.Infra])

    on_exit(fn ->
      if orig_stacks do
        Application.put_env(:ash_infra, :ash_infra_stacks, orig_stacks)
      else
        Application.delete_env(:ash_infra, :ash_infra_stacks)
      end

      if orig_default do
        Application.put_env(:ash_infra, :default_stack, orig_default)
      else
        Application.delete_env(:ash_infra, :default_stack)
      end
    end)

    tmp_dir = Path.join(System.tmp_dir!(), "ash_infra_auto_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp_dir)
    on_exit(fn -> File.rm_rf!(tmp_dir) end)

    check_out =
      capture_io(fn ->
        Mix.Task.rerun("ash_infra.check", [])
      end)

    assert check_out =~ "AshInfra check passed for TestApp.Infra"

    inspect_out =
      capture_io(fn ->
        Mix.Task.rerun("ash_infra.inspect", [])
      end)

    assert inspect_out =~ "Stack:     TestApp.Infra"

    json_path = Path.join(tmp_dir, "ash_infra.json")

    capture_io(fn ->
      Mix.Task.rerun("ash_infra.emit", ["--output", json_path])
    end)

    assert File.exists?(json_path)

    env_out =
      capture_io(fn ->
        Mix.Task.rerun("ash_infra.local.env", ["--namespace", "wt-auto", "--port", "4040"])
      end)

    assert env_out =~ "export DATABASE_URL="
    assert env_out =~ ~s(export PORT="4040")
  end
end
