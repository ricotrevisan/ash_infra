defmodule AshInfra.Resource.Entities do
  @moduledoc """
  DSL entity structs declared inside an `Ash.Resource`'s `infra do ... end` section.

  All capability references are atoms only — resources never reference a Stack
  module directly, guaranteeing zero compile-time dependency cycles.
  """

  defmodule UsesBucket do
    @moduledoc "Declares that an Ash resource uses a named bucket capability."
    defstruct [:name, access: [:read, :write], reason: nil, __spark_metadata__: nil]
  end

  defmodule UsesEmail do
    @moduledoc "Declares that an Ash resource uses a named email capability."
    defstruct [:name, reason: nil, __spark_metadata__: nil]
  end

  defmodule UsesSecret do
    @moduledoc "Declares that an Ash resource uses a named secret capability."
    defstruct [:name, required: true, reason: nil, __spark_metadata__: nil]
  end

  defmodule RequiresPostgresExtension do
    @moduledoc "Declares that an Ash resource requires a specific PostgreSQL extension."
    defstruct [:name, database: nil, reason: nil, __spark_metadata__: nil]
  end
end
