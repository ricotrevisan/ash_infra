defmodule AshInfra.MigrationsTest do
  use ExUnit.Case, async: true
  @moduletag :tmp_dir
  setup %{tmp_dir: dir} do
    on_exit(fn -> File.rm_rf!(dir) end)
  end

  test "optional metadata fingerprints scripts without running them", %{tmp_dir: dir} do
    refute Jason.decode!(AshInfra.Manifest.to_json(TestApp.Infra))["metadata"]["migrations"]
    path = Path.join(dir, "42_add_dates.exs")
    File.write!(path, "raise :do_not_run")
    export = fn -> AshInfra.Manifest.to_json(TestApp.Infra, migrations: dir) end
    json = export.()
    assert byte_size(Jason.decode!(json)["metadata"]["migrations"]["42_add_dates.exs"]) == 64
    File.write!(path, "# changed")
    refute json == export.()
    File.write!(Path.join(dir, "42_collision.exs"), "")
    assert_raise ArgumentError, ~r/duplicate/, export
  end

  test "refuses ambiguous trees", %{tmp_dir: dir} do
    File.mkdir!(Path.join(dir, "nested"))
    assert_raise ArgumentError, ~r/nested/, fn -> AshInfra.Migrations.inventory!(dir) end
  end
end
