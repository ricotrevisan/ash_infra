<img src="assets/icon.svg" width="64" height="64" alt="">

# AshInfra

> **Model your domain, derive the infra requirements.**

AshInfra extends Ash's declarative philosophy one layer down: your Ash domains and resources declare *what infrastructure capabilities they need*, AshInfra derives an explainable `AshInfra.Spec` with full provenance, verifies contracts before deploy, resolves concrete providers purely at runtime (build-once, promote-everywhere), and feeds thin, zero-state consumers.

AshInfra is **not** a Terraform/OpenTofu replacement and never stores or reconciles cloud state files.

## Architecture

### Layer 1 — Core Contract & Runtime
- **`AshInfra.Stack`** (`Spark.Dsl`): declares application capability contracts (`app`, `postgres`, `bucket`, `email`, `secret`, `secrets`) with zero hardcoded cloud providers and zero secret values.
- **`AshInfra.Resource`** (`Spark.Dsl.Extension`): lets `Ash.Resource` modules declare `uses_bucket`, `uses_email`, `uses_secret`, and `requires_postgres_extension` **by atom only** — zero compile-time dependency cycles with the stack.
- **`AshInfra.Intent` & `AshInfra.Spec`**: inverted extension intent protocol that merges stack declarations, resource usage, Ash introspection (`Ash.Type.CiString` -> `:citext`, multitenancy, optional `AshPostgres`/`AshOban`/`AshAuthentication`), and custom `AshInfra.Intent` extensions into an explainable `%AshInfra.Spec{}` with `%AshInfra.Provenance{}` on every requirement.
- **`AshInfra.Verifier` (`mix ash_infra.check`)**: compile-time Spark verifiers + cross-module contract checks (undeclared buckets/emails/secrets, `.env.schema` key verification for `varlock`, and secret-hygiene checks).
- **`AshInfra.Runtime` & `AshInfra.ConfigProvider`**: runtime-only bindings (`AshInfra.bucket/2`, `AshInfra.email/2`, `AshInfra.secret!/3`) with a `Config.Provider` for OTP releases promoting across `:preview`, `:staging`, and `:prod` without `MIX_ENV`-baked providers.
- **`AshInfra.Preflight` (`AshInfra.preflight!/2`)**: boot-time verification of required secrets, runtime adapters, and live probes (`db_probe`, `bucket_probe`, `email_probe`) with Ash-attributed failure messages.
- **`AshInfra.Manifest` (`mix ash_infra.emit`)**: emits a deterministic, sorted, zero-secret JSON manifest (`ash_infra.json`, `schema_version: 1`).

### Layer 2 — Thin Consumers (v0.1)
- **`AshInfra.Consumers.Local` (`mix ash_infra.local.env`)**: generates isolated Postgres database names, S3/RustFS bucket names, a deterministic default port (overridable via `--port`), and HTTPS URL env vars per git worktree or `MIX_TEST_PARTITION`.
- **`AshInfra.Consumers.OpenTofu` (`mix ash_infra.emit --format opentofu`)**: emits clean, deterministic, zero-state HCL (`variables.tf`, `main.tf`, `outputs.tf`, `ash_infra.auto.tfvars.json`) keeping operational choices (sizing, HA, region, VPC) as explicit variables.

## Quick Start

### Install with Igniter (Recommended)

```bash
mix igniter.install ash_infra
```

This automatically:
- Imports `:ash_infra` in `.formatter.exs`
- Discovers your configured `:ash_domains` (and `Ash.Domain` modules), PostgreSQL / Ecto repos, and `.env.schema`
- Generates `lib/<app>/infra.ex` (`<AppModule>.Infra`) with `use AshInfra.Stack`
- Configures `config :<app>, ash_infra_stacks: [<AppModule>.Infra]` so `mix ash_infra.inspect`, `check`, `emit`, and `local.env` work with zero extra flags

### 1. Declare Capability Usage on Ash Resources

Resources only reference capability names as atoms (never referencing `MyApp.Infra`):

```elixir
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
```

### 2. Declare Your Application Stack

```elixir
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
    from "billing@mail.example.com"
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
```

### 3. Use Capabilities at Runtime

```elixir
bucket = AshInfra.bucket(MyApp.Infra, :uploads)
:ok = AshInfra.Bucket.put(bucket, "receipts/inv-1.pdf", pdf_bytes)
{:ok, bytes} = AshInfra.Bucket.get(bucket, "receipts/inv-1.pdf")

email = AshInfra.email(MyApp.Infra, :mail)
{:ok, _} = AshInfra.Email.deliver(email, %{
  to: "customer@example.com",
  subject: "Your invoice",
  text: "Attached."
})

stripe_key = AshInfra.secret!(MyApp.Infra, :stripe_secret_key)
```

### 4. Boot-Time Release Wiring & Preflight

Configure `AshInfra.ConfigProvider` in your OTP release (`mix.exs`) and wire the runtime HTTP transport for `CloudflareHTTPS` in `config/runtime.exs` (merged cleanly with `ConfigProvider` defaults):

```elixir
# mix.exs
releases: [
  my_app: [
    config_providers: [
      {AshInfra.ConfigProvider,
        stack: MyApp.Infra,
        stage_env: "ASH_INFRA_STAGE",
        default_stage: "prod"}
    ]
  ]
]

# config/runtime.exs
config :ash_infra, MyApp.Infra,
  emails: %{
    mail: [http_client: &MyApp.HTTP.send/1]
  }
```

And run `AshInfra.preflight!/2` during application boot with a live probe against PostgreSQL's `pg_extension` catalog:

```elixir
AshInfra.preflight!(MyApp.Infra,
  db_probe: fn _pg ->
    case Ecto.Adapters.SQL.query(MyApp.Repo, "SELECT extname FROM pg_extension", []) do
      {:ok, %{rows: rows}} -> {:ok, %{extensions: Enum.map(rows, &hd/1)}}
      {:error, _reason} -> {:error, :connection_failed}
    end
  end
)
```

If `:citext` is missing on the target database, preflight fails immediately with Ash provenance:

```text
Missing Postgres extension :citext (required by MyApp.Accounts.User via AshInfra.Intent.AshExtensions (attribute :email uses Ash.Type.CiString), ...)
```

## Mix CLI Commands

If you installed via `mix igniter.install ash_infra`, your stack is already registered in `config/config.exs` and all commands auto-discover it without `--stack`:

```elixir
config :my_app, ash_infra_stacks: [MyApp.Infra]
# (or: config :ash_infra, default_stack: MyApp.Infra)
```

| Command | Purpose |
| --- | --- |
| `mix igniter.install ash_infra` | Install AshInfra, generate `<AppModule>.Infra`, and wire `config/config.exs` |
| `mix ash_infra.check` | Verify resource↔stack contracts, `.env.schema` keys, and secret hygiene |
| `mix ash_infra.inspect` | Print a human-readable explainable report of all requirements and provenance |
| `mix ash_infra.emit` | Emit deterministic, zero-secret `ash_infra.json` |
| `mix ash_infra.emit --check` | Fail if the JSON manifest is missing or stale, without rewriting it |
| `mix ash_infra.emit --format opentofu --out infra/generated` | Emit zero-state OpenTofu `.tf` + `ash_infra.auto.tfvars.json` files |
| `mix ash_infra.local.env --namespace feat-billing [--port 4040]` | Print isolated shell `export` (or `--format dotenv`) vars with deterministic default port for worktrees / CI |

Pass `--stack MyApp.Infra` to any command to target a specific stack explicitly.

## Ecto migration inventory

For one Postgres database, add `--migrations priv/repo/migrations` to both
`mix ash_infra.emit` and `mix ash_infra.emit --check`. This adds a sorted
`metadata.migrations` map of Ecto filenames to SHA-256 digests. Only a flat
folder of regular files and unique positive versions is supported. Scripts
are never evaluated. This describes the source tree; only the deployment
host can determine which versions are pending or authorize a backup.

## Using the manifest with deployer

Run `mix ash_infra.emit` and commit `ash_infra.json` at the application repository root.
In CI, run `mix ash_infra.check` to verify the stack and `mix ash_infra.emit --check`
to compare the committed file with a fresh export. Neither requires production credentials.

For the Rust deployer, add this to the application's `[[apps]]` entry:

```toml
[apps.infrastructure]
manifest = "ash_infra.json"
preflight = "warn"
```

Before building, deployer compares required environment names with its configured
`env_files` and lists PostgreSQL requirements. This is advisory: it does not check
Compose overrides. Deployer only checks PostgreSQL if the operator configures a
`postgres_service`. Use `AshInfra.preflight!/2` with a live probe in the app to
verify the runtime environment.

## Custom `AshInfra.Intent` Extensions

Any Spark extension or module can implement `AshInfra.Intent`:

```elixir
defmodule MyApp.SearchExtension do
  use Spark.Dsl.Extension
  @behaviour AshInfra.Intent

  @impl true
  def infra_intent(resource) do
    provenance = AshInfra.Provenance.new(
      resource: resource,
      extension: __MODULE__,
      reason: "full-text trigram search enabled"
    )

    [
      AshInfra.Requirement.new(
        :postgres,
        :db,
        %{extensions: [:pg_trgm], extension_sources: %{pg_trgm: [provenance]}},
        [provenance]
      )
    ]
  end
end
```

Extensions added to an `Ash.Resource` are automatically discovered by `AshInfra.Spec.build/2`.

## Development & Verification

```bash
mix compile --warnings-as-errors
mix format --check-formatted
mix test
```
