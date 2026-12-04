defmodule AshInfra.Resource do
  @moduledoc """
  Spark DSL extension for `Ash.Resource` modules to declare infrastructure capability usage.

  Resources reference capabilities **by atom only** (never referencing a stack module),
  preventing compile-time dependency cycles between resources and `AshInfra.Stack`.

  ## Example

      defmodule MyApp.Billing.Invoice do
        use Ash.Resource,
          domain: MyApp.Billing,
          extensions: [AshInfra.Resource]

        infra do
          uses_bucket :uploads, access: [:read, :write]
          uses_email :mail
          uses_secret :stripe_secret_key
        end
      end
  """

  alias AshInfra.Resource.Entities.{
    RequiresPostgresExtension,
    UsesBucket,
    UsesEmail,
    UsesSecret
  }

  alias AshInfra.Resource.Verifiers.ValidateUsage

  @uses_bucket %Spark.Dsl.Entity{
    name: :uses_bucket,
    describe: "Declares that this resource reads/writes an object storage bucket capability.",
    target: UsesBucket,
    args: [:name],
    schema: [
      name: [
        type: :atom,
        required: true,
        doc: "Logical bucket name declared in the application's `AshInfra.Stack`."
      ],
      access: [
        type: {:list, :atom},
        default: [:read, :write],
        doc: "Required access modes (`:read`, `:write`, `:delete`, `:list`)."
      ],
      reason: [
        type: :string,
        doc: "Optional provenance explanation for why this resource uses the bucket."
      ]
    ]
  }

  @uses_email %Spark.Dsl.Entity{
    name: :uses_email,
    describe: "Declares that this resource sends outbound email via a named capability.",
    target: UsesEmail,
    args: [:name],
    schema: [
      name: [
        type: :atom,
        required: true,
        doc: "Logical email capability name declared in the application's `AshInfra.Stack`."
      ],
      reason: [
        type: :string,
        doc: "Optional provenance explanation for why this resource sends email."
      ]
    ]
  }

  @uses_secret %Spark.Dsl.Entity{
    name: :uses_secret,
    describe: "Declares that this resource requires a named secret capability at runtime.",
    target: UsesSecret,
    args: [:name],
    schema: [
      name: [
        type: :atom,
        required: true,
        doc: "Logical secret name declared in the application's `AshInfra.Stack`."
      ],
      required: [
        type: :boolean,
        default: true,
        doc: "Whether the secret is required for this resource to function."
      ],
      reason: [
        type: :string,
        doc: "Optional provenance explanation for why this resource uses the secret."
      ]
    ]
  }

  @requires_postgres_extension %Spark.Dsl.Entity{
    name: :requires_postgres_extension,
    describe: "Declares that this resource requires a specific PostgreSQL extension.",
    target: RequiresPostgresExtension,
    args: [:name],
    schema: [
      name: [
        type: :atom,
        required: true,
        doc: "PostgreSQL extension name (e.g. `:citext`, `:\"uuid-ossp\"`, `:pg_trgm`)."
      ],
      database: [
        type: :atom,
        doc: "Logical postgres database capability name (defaults to stack's primary database)."
      ],
      reason: [
        type: :string,
        doc: "Optional provenance explanation."
      ]
    ]
  }

  @infra %Spark.Dsl.Section{
    name: :infra,
    describe: "Declares infrastructure capabilities used by this Ash resource.",
    entities: [@uses_bucket, @uses_email, @uses_secret, @requires_postgres_extension]
  }

  use Spark.Dsl.Extension,
    sections: [@infra],
    verifiers: [ValidateUsage]
end
