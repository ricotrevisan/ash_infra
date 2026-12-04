defmodule AshInfra.InstallTaskTest do
  use ExUnit.Case, async: true

  import Igniter.Test

  describe "mix ash_infra.install" do
    test "installs into a minimal project, patches config & formatter, and emits next-steps notice" do
      igniter =
        test_project(
          files: %{
            "config/config.exs" => """
            import Config
            """
          }
        )
        |> Igniter.compose_task("ash_infra.install", [])

      igniter
      |> assert_creates("lib/test/infra.ex", """
      defmodule Test.Infra do
        use AshInfra.Stack

        app :web do
          https(true)
          port_env("PORT")
          domains([])
        end

        # Declare additional capability contracts here, then reference them by atom
        # from Ash resources via `extensions: [AshInfra.Resource]`:
        #
        # bucket :uploads do
        #   public false
        #   cors true
        # end
        #
        # email :mail do
        #   domain "mail.example.com"
        #   transport :https
        # end
        #
        # secret :stripe_secret_key do
        #   env "STRIPE_SECRET_KEY"
        #   required true
        #   source :varlock
        # end
      end
      """)
      |> assert_has_patch("config/config.exs", """
      + |config :test, ash_infra_stacks: [Test.Infra]
      """)
      |> assert_has_patch(".formatter.exs", """
      + |  import_deps: [:ash_infra]
      """)

      assert Enum.any?(igniter.notices, fn notice ->
               notice =~ "Test.Infra" and
                 notice =~ "mix ash_infra.inspect" and
                 notice =~ "mix ash_infra.check" and
                 notice =~ "mix ash_infra.local.env --namespace <slug>" and
                 notice =~ "mix ash_infra.emit"
             end)
    end

    test "discovers configured ash_domains, Ash.Domain modules, Postgres/Ecto repo, and .env.schema" do
      igniter =
        test_project(
          app_name: :acme,
          files: %{
            "config/config.exs" => """
            import Config

            config :acme,
              ash_domains: [Acme.Accounts],
              ecto_repos: [Acme.Repo]
            """,
            "lib/acme/billing.ex" => """
            defmodule Acme.Billing do
              use Ash.Domain
            end
            """,
            ".env.schema" => """
            DATABASE_URL=
            """
          }
        )
        |> Igniter.compose_task("ash_infra.install", [])

      igniter
      |> assert_creates("lib/acme/infra.ex", """
      defmodule Acme.Infra do
        use AshInfra.Stack

        app :web do
          https(true)
          port_env("PORT")
          domains([Acme.Accounts, Acme.Billing])
        end

        postgres :db do
          version("16")
          extensions([:citext, :"uuid-ossp"])
        end

        secrets do
          schema_path(".env.schema")
          required([:database_url])
        end

        # Declare additional capability contracts here, then reference them by atom
        # from Ash resources via `extensions: [AshInfra.Resource]`:
        #
        # bucket :uploads do
        #   public false
        #   cors true
        # end
        #
        # email :mail do
        #   domain "mail.example.com"
        #   transport :https
        # end
        #
        # secret :stripe_secret_key do
        #   env "STRIPE_SECRET_KEY"
        #   required true
        #   source :varlock
        # end
      end
      """)
      |> assert_has_patch("config/config.exs", """
      + |  ash_infra_stacks: [Acme.Infra]
      """)
    end

    test "supports --stack option to customize generated stack module" do
      test_project(app_name: :acme)
      |> Igniter.compose_task("ash_infra.install", ["--stack", "Acme.CustomStack"])
      |> assert_creates("lib/acme/custom_stack.ex")
      |> assert_creates("config/config.exs", """
      import Config
      config :acme, ash_infra_stacks: [Acme.CustomStack]
      """)
    end

    test "is idempotent when run a second time" do
      test_project(
        app_name: :acme,
        files: %{
          "config/config.exs" => """
          import Config

          config :acme,
            ash_domains: [Acme.Accounts],
            ecto_repos: [Acme.Repo]
          """,
          "lib/acme/billing.ex" => """
          defmodule Acme.Billing do
            use Ash.Domain
          end
          """,
          ".env.schema" => "DATABASE_URL=\n"
        }
      )
      |> Igniter.compose_task("ash_infra.install", [])
      |> apply_igniter!()
      |> Igniter.compose_task("ash_infra.install", [])
      |> assert_unchanged()
    end

    test "detects PostgreSQL from a repo module using AshPostgres.Repo without ecto_repos config" do
      test_project(
        app_name: :pgapp,
        files: %{
          "lib/pgapp/repo.ex" => """
          defmodule Pgapp.Repo do
            use AshPostgres.Repo, otp_app: :pgapp
          end
          """
        }
      )
      |> Igniter.compose_task("ash_infra.install", [])
      |> assert_creates("lib/pgapp/infra.ex", """
      defmodule Pgapp.Infra do
        use AshInfra.Stack

        app :web do
          https(true)
          port_env("PORT")
          domains([])
        end

        postgres :db do
          version("16")
          extensions([:citext, :"uuid-ossp"])
        end

        secrets do
          required([:database_url])
        end

        # Declare additional capability contracts here, then reference them by atom
        # from Ash resources via `extensions: [AshInfra.Resource]`:
        #
        # bucket :uploads do
        #   public false
        #   cors true
        # end
        #
        # email :mail do
        #   domain "mail.example.com"
        #   transport :https
        # end
        #
        # secret :stripe_secret_key do
        #   env "STRIPE_SECRET_KEY"
        #   required true
        #   source :varlock
        # end
      end
      """)
    end
  end
end
