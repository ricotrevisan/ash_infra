defmodule AshInfra.Stack do
  @moduledoc """
  Declares application-level infrastructure capability contracts.

  An `AshInfra.Stack` specifies *what* capabilities the application needs
  (`app`, `postgres`, `bucket`, `email`, `secret`, `secrets`), never cloud-provider
  implementations or raw secret values. Runtime provider bindings are resolved
  separately via `AshInfra.ConfigProvider` or runtime application config.

  ## Example

      defmodule MyApp.Infra do
        use AshInfra.Stack

        app :web do
          https true
          port_env "PORT"
          domains [MyApp.Accounts, MyApp.Billing]
        end

        postgres :db do
          version "16"
          extensions [:citext, :"uuid-ossp"]
        end

        bucket :uploads do
          public false
          cors true
        end

        email :mail do
          domain "mail.example.com"
          transport :https
        end

        secret :stripe_secret_key do
          env "STRIPE_SECRET_KEY"
          required true
          source :varlock
        end

        secrets do
          schema_path ".env.schema"
          required [:database_url]
        end
      end
  """

  use Spark.Dsl,
    default_extensions: [extensions: [AshInfra.Stack.Dsl]]
end
