defmodule AshInfra.DslAndVerifierTest do
  use ExUnit.Case, async: true

  import Spark.Test

  alias AshInfra.Error

  describe "compile-time Spark DSL validation" do
    test "rejects duplicate bucket capability names at compile time" do
      error =
        assert_dsl_error do
          defmodule Elixir.AshInfra.TestDupBucketStack do
            use AshInfra.Stack

            bucket :uploads do
              public false
            end

            bucket :uploads do
              public true
            end
          end
        end

      assert Exception.message(error) =~ "Duplicate bucket capability :uploads"
    end

    test "rejects invalid environment variable names at compile time" do
      error =
        assert_dsl_error do
          defmodule Elixir.AshInfra.TestBadEnvStack do
            use AshInfra.Stack

            secret :stripe do
              env "lowercase_bad"
            end
          end
        end

      assert Exception.message(error) =~ "Environment variable name must match"
    end

    test "rejects invalid email domain at compile time" do
      error =
        assert_dsl_error do
          defmodule Elixir.AshInfra.TestBadEmailStack do
            use AshInfra.Stack

            email :mail do
              domain "notadomain"
            end
          end
        end

      assert Exception.message(error) =~ "Email domain must be a valid domain name"
    end

    test "rejects invalid uses_bucket access permissions on AshInfra.Resource" do
      error =
        assert_dsl_error do
          defmodule Elixir.AshInfra.TestBadAccessDomain do
            use Ash.Domain, validate_config_inclusion?: false
          end

          defmodule Elixir.AshInfra.TestBadAccessResource do
            use Ash.Resource,
              domain: Elixir.AshInfra.TestBadAccessDomain,
              data_layer: Ash.DataLayer.Ets,
              extensions: [AshInfra.Resource]

            attributes do
              uuid_primary_key :id
            end

            infra do
              uses_bucket :uploads, access: [:admin_root]
            end
          end
        end

      assert Exception.message(error) =~ "invalid access permissions"
    end
  end

  describe "zero compile-cycle guarantee" do
    test "Ash.Resource with AshInfra.Resource compiles independently of any Stack module" do
      # References capabilities strictly by atom (:independent_bucket, :independent_mail, :independent_secret)
      # with NO Stack module defined anywhere.
      code = """
      defmodule AshInfra.IndependentDomain do
        use Ash.Domain, validate_config_inclusion?: false

        resources do
          resource AshInfra.IndependentResource
        end
      end

      defmodule AshInfra.IndependentResource do
        use Ash.Resource,
          domain: AshInfra.IndependentDomain,
          data_layer: Ash.DataLayer.Ets,
          extensions: [AshInfra.Resource]

        attributes do
          uuid_primary_key :id
        end

        infra do
          uses_bucket :independent_bucket, access: [:read]
          uses_email :independent_mail
          uses_secret :independent_secret
        end
      end
      """

      compiled = Code.compile_string(code)
      assert Enum.any?(compiled, fn {mod, _} -> mod == AshInfra.IndependentResource end)

      assert [%{name: :independent_bucket, access: [:read]}] =
               AshInfra.Resource.Info.uses_buckets(AshInfra.IndependentResource)
    end
  end

  describe "cross-module verification (AshInfra.verify/2)" do
    test "passes for valid TestApp.Infra stack" do
      assert :ok = AshInfra.verify(TestApp.Infra)
      assert :ok = AshInfra.verify!(TestApp.Infra)
    end

    test "fails with structured errors when resource uses undeclared bucket, email, or secret" do
      code = """
      defmodule AshInfra.BrokenDomain do
        use Ash.Domain, validate_config_inclusion?: false

        resources do
          resource AshInfra.BrokenResource
        end
      end

      defmodule AshInfra.BrokenResource do
        use Ash.Resource,
          domain: AshInfra.BrokenDomain,
          data_layer: Ash.DataLayer.Ets,
          extensions: [AshInfra.Resource]

        attributes do
          uuid_primary_key :id
        end

        infra do
          uses_bucket :missing_bucket
          uses_email :missing_email
          uses_secret :missing_secret
        end
      end

      defmodule AshInfra.BrokenStack do
        use AshInfra.Stack

        app :web do
          domains [AshInfra.BrokenDomain]
        end
      end
      """

      Code.compile_string(code)

      assert {:error, errors} = AshInfra.verify(AshInfra.BrokenStack)
      codes = Enum.map(errors, & &1.code) |> Enum.sort()
      assert codes == [:undeclared_bucket, :undeclared_email, :undeclared_secret]

      Enum.each(errors, fn %Error{} = err ->
        assert err.resource == AshInfra.BrokenResource
        assert err.stack == AshInfra.BrokenStack
        assert length(err.sources) == 1
      end)

      assert_raise AshInfra.VerificationError, ~r/missing_bucket/, fn ->
        AshInfra.verify!(AshInfra.BrokenStack)
      end
    end

    test "validates required secrets against .env.schema (varlock) file" do
      tmp_dir =
        Path.join(System.tmp_dir!(), "ash_infra_schema_#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf!(tmp_dir) end)

      incomplete_schema = Path.join(tmp_dir, ".env.schema.incomplete")

      File.write!(incomplete_schema, """
      # varlock schema
      # @required
      DATABASE_URL=postgres://localhost/app
      """)

      assert {:error, [error]} = AshInfra.verify(TestApp.Infra, schema_path: incomplete_schema)
      assert error.code == :missing_schema_key
      assert error.name == :stripe_secret_key
      assert error.message =~ "STRIPE_SECRET_KEY"

      complete_schema = Path.join(tmp_dir, ".env.schema.complete")

      File.write!(complete_schema, """
      # @required
      DATABASE_URL=
      # @sensitive
      STRIPE_SECRET_KEY=
      """)

      assert :ok = AshInfra.verify(TestApp.Infra, schema_path: complete_schema)

      missing_schema = Path.join(tmp_dir, ".env.schema.nonexistent")
      assert {:error, [missing_err]} = AshInfra.verify(TestApp.Infra, schema_path: missing_schema)
      assert missing_err.code == :missing_env_schema
    end
  end
end
