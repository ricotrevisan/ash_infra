defmodule AshInfra.Stack.Entities do
  @moduledoc """
  DSL entity structs declared inside an `AshInfra.Stack` module.
  """

  defmodule App do
    @moduledoc "Declared HTTP/application entry point and Ash domains."
    defstruct [:name, https: true, port_env: "PORT", domains: [], __spark_metadata__: nil]
  end

  defmodule Postgres do
    @moduledoc "Declared PostgreSQL database capability contract."
    defstruct [
      :name,
      version: "16",
      extensions: [],
      database_url_env: "DATABASE_URL",
      __spark_metadata__: nil
    ]
  end

  defmodule Bucket do
    @moduledoc "Declared object storage bucket capability contract."
    defstruct [:name, public: false, cors: false, description: nil, __spark_metadata__: nil]
  end

  defmodule Email do
    @moduledoc "Declared outbound email capability contract."
    defstruct [:name, :domain, transport: :https, from: nil, __spark_metadata__: nil]
  end

  defmodule Secret do
    @moduledoc "Declared secret contract (env var name and metadata only, never values)."
    defstruct [
      :name,
      :env,
      required: true,
      source: :env,
      description: nil,
      __spark_metadata__: nil
    ]
  end
end
