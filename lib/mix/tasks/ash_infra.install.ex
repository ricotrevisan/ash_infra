if Code.ensure_loaded?(Igniter.Mix.Task) do
  defmodule Mix.Tasks.AshInfra.Install do
    @shortdoc "Installs AshInfra into a project via `mix igniter.install ash_infra`"

    @moduledoc """
    Installs and configures `AshInfra` in an Elixir / Ash project.

    Should be invoked via:

        mix igniter.install ash_infra

    ## What it does

    1. Imports `:ash_infra` into `.formatter.exs` so DSL syntax formats cleanly.
    2. Inspects the project for configured `:ash_domains` (and `use Ash.Domain` modules),
       PostgreSQL / Ecto repositories, and an existing `.env.schema` file.
    3. Generates `<AppModule>.Infra` (`lib/<app>/infra.ex`) using `AshInfra.Stack`
       (skipped if it already exists, making re-runs idempotent).
    4. Configures `config :<app>, ash_infra_stacks: [<AppModule>.Infra]` in
       `config/config.exs` so `mix ash_infra.*` tasks work without `--stack`.
    5. Prints next-step CLI commands (`inspect`, `check`, `local.env`, `emit`).

    ## Options

    - `--stack` - Override the generated stack module name (defaults to `<AppModule>.Infra`).
    """

    use Igniter.Mix.Task

    alias Igniter.Code.List, as: CodeList
    alias Igniter.Project.{Application, Config, Deps, Formatter, Module}

    @impl Igniter.Mix.Task
    def info(_argv, _composing_task) do
      %Igniter.Mix.Task.Info{
        group: :ash_infra,
        example: "mix igniter.install ash_infra",
        schema: [
          stack: :string
        ]
      }
    end

    @impl Igniter.Mix.Task
    def igniter(igniter) do
      app_name = Application.app_name(igniter)
      infra_module = resolve_infra_module(igniter)

      {igniter, domains} = discover_domains(igniter, app_name)
      {igniter, has_postgres?} = detect_postgres(igniter, app_name)
      has_env_schema? = Igniter.exists?(igniter, ".env.schema")

      igniter =
        igniter
        |> Formatter.import_dep(:ash_infra)
        |> maybe_create_infra_module(infra_module, domains, has_postgres?, has_env_schema?)
        |> Config.configure(
          "config.exs",
          app_name,
          [:ash_infra_stacks],
          [infra_module],
          updater: fn list ->
            CodeList.append_new_to_list(list, infra_module)
          end
        )
        |> Igniter.add_notice(next_steps_notice(infra_module))

      igniter
    end

    defp resolve_infra_module(igniter) do
      case igniter.args.options[:stack] do
        name when is_binary(name) and name != "" ->
          Elixir.Module.concat([name])

        _ ->
          Module.module_name(igniter, "Infra")
      end
    end

    defp maybe_create_infra_module(igniter, infra_module, domains, has_postgres?, has_env_schema?) do
      case Module.module_exists(igniter, infra_module) do
        {true, igniter} ->
          igniter

        {false, igniter} ->
          body = build_stack_body(domains, has_postgres?, has_env_schema?)
          Module.create_module(igniter, infra_module, body)
      end
    end

    defp build_stack_body(domains, has_postgres?, has_env_schema?) do
      domains_literal =
        case domains do
          [] -> "[]"
          list -> "[" <> Enum.map_join(list, ", ", &inspect/1) <> "]"
        end

      postgres_block =
        if has_postgres? do
          """

          postgres :db do
            version "16"
            extensions [:citext, :"uuid-ossp"]
          end
          """
        else
          ""
        end

      secrets_block =
        cond do
          has_env_schema? and has_postgres? ->
            """

            secrets do
              schema_path ".env.schema"
              required [:database_url]
            end
            """

          has_env_schema? ->
            """

            secrets do
              schema_path ".env.schema"
              required []
            end
            """

          has_postgres? ->
            """

            secrets do
              required [:database_url]
            end
            """

          true ->
            ""
        end

      """
      use AshInfra.Stack

      app :web do
        https true
        port_env "PORT"
        domains #{domains_literal}
      end
      #{postgres_block}#{secrets_block}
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
      """
    end

    defp discover_domains(igniter, app_name) do
      igniter =
        igniter
        |> Igniter.include_existing_file("config/config.exs")
        |> include_project_elixir_files()

      configured = extract_configured_domains(igniter, app_name)

      {igniter, source_domains} =
        Module.find_all_matching_modules(igniter, fn _mod, zipper ->
          match?({:ok, _}, Igniter.Code.Module.move_to_use(zipper, Ash.Domain))
        end)

      domains =
        (configured ++ source_domains)
        |> Enum.uniq()
        |> Enum.sort_by(&inspect/1)

      {igniter, domains}
    end

    defp include_project_elixir_files(igniter) do
      if igniter.assigns[:test_mode?] do
        igniter.assigns
        |> Map.get(:test_files, %{})
        |> Map.keys()
        |> Enum.filter(&(String.starts_with?(&1, "lib/") and String.ends_with?(&1, ".ex")))
        |> Enum.reduce(igniter, &Igniter.include_existing_file(&2, &1))
      else
        Igniter.include_all_elixir_files(igniter)
      end
    end

    defp extract_configured_domains(igniter, app_name) do
      case Rewrite.source(igniter.rewrite, "config/config.exs") do
        {:ok, source} ->
          source
          |> Rewrite.Source.get(:quoted)
          |> collect_ash_domains_from_ast(app_name)

        _ ->
          []
      end
    end

    defp collect_ash_domains_from_ast(ast, app_name) do
      {_, found} =
        Macro.prewalk(ast, [], fn
          # config :my_app, :ash_domains, [MyApp.Accounts, ...]
          {:config, _, [app_arg, key_arg, list_arg]} = node, acc ->
            if unwrap_atom(app_arg) == app_name and unwrap_atom(key_arg) == :ash_domains do
              {node, acc ++ extract_module_list(list_arg)}
            else
              {node, acc}
            end

          # config :my_app, ash_domains: [MyApp.Accounts, ...]
          {:config, _, [app_arg, kw_arg]} = node, acc when is_list(kw_arg) ->
            if unwrap_atom(app_arg) == app_name do
              domains =
                kw_arg
                |> Enum.flat_map(fn
                  {k, v} ->
                    if unwrap_atom(k) == :ash_domains, do: extract_module_list(v), else: []

                  _ ->
                    []
                end)

              {node, acc ++ domains}
            else
              {node, acc}
            end

          node, acc ->
            {node, acc}
        end)

      found
    end

    defp unwrap_atom({:__block__, _, [atom]}) when is_atom(atom), do: atom
    defp unwrap_atom(atom) when is_atom(atom), do: atom
    defp unwrap_atom(_), do: nil

    defp extract_module_list({:__block__, _, [list]}) when is_list(list),
      do: extract_module_list(list)

    defp extract_module_list(list) when is_list(list) do
      Enum.flat_map(list, fn
        {:__aliases__, _, parts} ->
          if Enum.all?(parts, &is_atom/1), do: [Elixir.Module.concat(parts)], else: []

        {:__block__, _, [{:__aliases__, _, parts}]} ->
          if Enum.all?(parts, &is_atom/1), do: [Elixir.Module.concat(parts)], else: []

        _ ->
          []
      end)
    end

    defp extract_module_list(_), do: []

    defp detect_postgres(igniter, app_name) do
      has_dep? =
        Deps.has_dep?(igniter, :ash_postgres) or Deps.has_dep?(igniter, :ecto_sql)

      has_repo_config? =
        Config.configures_key?(igniter, "config.exs", app_name, [:ecto_repos])

      if has_dep? or has_repo_config? do
        {igniter, true}
      else
        {igniter, repo_modules} =
          Module.find_all_matching_modules(igniter, fn _mod, zipper ->
            match?({:ok, _}, Igniter.Code.Module.move_to_use(zipper, AshPostgres.Repo)) or
              match?({:ok, _}, Igniter.Code.Module.move_to_use(zipper, Ecto.Repo))
          end)

        {igniter, repo_modules != []}
      end
    end

    defp next_steps_notice(infra_module) do
      """
      AshInfra has been installed with stack #{inspect(infra_module)}!

      Next steps:
        * Inspect derived requirements:   mix ash_infra.inspect
        * Verify contracts & env schema:  mix ash_infra.check
        * Generate local/worktree env:    mix ash_infra.local.env --namespace <slug>
        * Emit manifest or OpenTofu HCL:  mix ash_infra.emit
      """
    end
  end
else
  defmodule Mix.Tasks.AshInfra.Install do
    @shortdoc "Installs AshInfra into a project (requires Igniter)"

    @moduledoc """
    Installs and configures `AshInfra` in an Elixir / Ash project.

    Requires `:igniter` to be installed. Run:

        mix igniter.install ash_infra
    """

    use Mix.Task

    @impl Mix.Task
    def run(_argv) do
      Mix.shell().error("""
      The task 'ash_infra.install' requires `:igniter` to be installed.

      Install AshInfra with Igniter:

          mix igniter.install ash_infra
      """)

      exit({:shutdown, 1})
    end
  end
end
