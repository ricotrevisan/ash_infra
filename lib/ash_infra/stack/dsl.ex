defmodule AshInfra.Stack.Dsl do
  @moduledoc """
  Spark DSL extension powering `AshInfra.Stack`.

  Declares capability contracts (`app`, `postgres`, `bucket`, `email`, `secret`, `secrets`)
  without binding compile-time cloud providers or secret values.
  """

  alias AshInfra.Stack.Entities.{App, Bucket, Email, Postgres, Secret}
  alias AshInfra.Stack.Verifiers.ValidateCapabilities

  @app %Spark.Dsl.Entity{
    name: :app,
    describe: "Declares an application HTTP contract and the Ash domains to inspect.",
    target: App,
    args: [:name],
    no_depend_modules: [:domains],
    schema: [
      name: [
        type: :atom,
        required: true,
        doc: "Logical application name (e.g. `:web`)."
      ],
      https: [
        type: :boolean,
        default: true,
        doc: "Whether the application expects HTTPS termination."
      ],
      port_env: [
        type: :string,
        default: "PORT",
        doc: "Environment variable supplying the listening HTTP port."
      ],
      domains: [
        type: {:list, :atom},
        default: [],
        doc: "Ash.Domain modules whose resources are inspected for infrastructure requirements."
      ]
    ]
  }

  @postgres %Spark.Dsl.Entity{
    name: :postgres,
    describe: "Declares a PostgreSQL database capability contract.",
    target: Postgres,
    args: [:name],
    schema: [
      name: [
        type: :atom,
        required: true,
        doc: "Logical database name (e.g. `:db`)."
      ],
      version: [
        type: :string,
        default: "16",
        doc: "Minimum/target PostgreSQL major version."
      ],
      extensions: [
        type: {:list, :atom},
        default: [],
        doc: "Required PostgreSQL extensions (e.g. `[:citext, :\"uuid-ossp\"]`)."
      ],
      database_url_env: [
        type: :string,
        default: "DATABASE_URL",
        doc: "Environment variable supplying the Postgres connection URL."
      ]
    ]
  }

  @bucket %Spark.Dsl.Entity{
    name: :bucket,
    describe: "Declares an object storage bucket capability contract.",
    target: Bucket,
    args: [:name],
    schema: [
      name: [
        type: :atom,
        required: true,
        doc: "Logical bucket name referenced by resources (e.g. `:uploads`)."
      ],
      public: [
        type: :boolean,
        default: false,
        doc: "Whether objects in this bucket are publicly readable."
      ],
      cors: [
        type: {:or, [:boolean, {:list, :string}, :map]},
        default: false,
        doc: "Whether browser CORS is required (`true`, allowed origins list, or config map)."
      ],
      description: [
        type: :string,
        doc: "Optional human-readable description of bucket purpose."
      ]
    ]
  }

  @email %Spark.Dsl.Entity{
    name: :email,
    describe: "Declares an outbound email capability contract.",
    target: Email,
    args: [:name],
    schema: [
      name: [
        type: :atom,
        required: true,
        doc: "Logical email capability name referenced by resources (e.g. `:mail`)."
      ],
      domain: [
        type: :string,
        required: true,
        doc: "Sending domain (e.g. `\"mail.example.com\"`)."
      ],
      transport: [
        type: {:one_of, [:https, :smtp, :api]},
        default: :https,
        doc: "Required transport protocol (defaults to `:https` for port-443 APIs)."
      ],
      from: [
        type: :string,
        doc: "Optional default From address."
      ]
    ]
  }

  @secret %Spark.Dsl.Entity{
    name: :secret,
    describe: "Declares a secret contract (env var name & metadata only, never values).",
    target: Secret,
    args: [:name],
    transform: {__MODULE__, :default_secret_env, []},
    schema: [
      name: [
        type: :atom,
        required: true,
        doc: "Logical secret name referenced by resources (e.g. `:stripe_secret_key`)."
      ],
      env: [
        type: :string,
        doc: "Environment variable name. Defaults to uppercased capability name."
      ],
      required: [
        type: :boolean,
        default: true,
        doc: "Whether this secret must be present at boot preflight."
      ],
      source: [
        type: {:one_of, [:env, :varlock, :runtime, :secret_manager]},
        default: :env,
        doc: "Expected secret source / schema manager (e.g. `:varlock`)."
      ],
      description: [
        type: :string,
        doc: "Optional description of why this secret is needed."
      ]
    ]
  }

  @capabilities %Spark.Dsl.Section{
    name: :capabilities,
    top_level?: true,
    describe: "Top-level capability declarations for an AshInfra stack.",
    no_depend_modules: [:intents],
    entities: [@app, @postgres, @bucket, @email, @secret],
    schema: [
      intents: [
        type: {:list, :atom},
        default: [],
        doc: "Additional `AshInfra.Intent` modules invoked when building the spec."
      ]
    ]
  }

  @secrets %Spark.Dsl.Section{
    name: :secrets,
    describe: "Stack-wide secret schema verification settings (e.g. varlock `.env.schema`).",
    schema: [
      schema_path: [
        type: :string,
        doc: "Path to `.env.schema` file checked during `AshInfra.verify/2`."
      ],
      required: [
        type: {:list, :atom},
        default: [],
        doc: "List of required secret names (atoms) verified against env and schema."
      ],
      source: [
        type: {:one_of, [:env, :varlock, :runtime, :secret_manager]},
        doc: "Default secret source for secrets listed in `required`."
      ]
    ]
  }

  use Spark.Dsl.Extension,
    sections: [@capabilities, @secrets],
    verifiers: [ValidateCapabilities]

  @doc false
  def default_secret_env(%Secret{name: name, env: nil} = secret) do
    {:ok, %{secret | env: name |> Atom.to_string() |> String.upcase()}}
  end

  def default_secret_env(%Secret{} = secret), do: {:ok, secret}
end
