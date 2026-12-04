defmodule AshInfra.SpecAndIntentTest do
  use ExUnit.Case, async: true

  alias AshInfra.{Provenance, Spec}

  test "builds an explainable AshInfra.Spec with merged provenance from stack, resources, AshExtensions, and custom intents" do
    spec = AshInfra.spec(TestApp.Infra, intents: [TestApp.ExtraMetricsIntent])

    assert spec.schema_version == 1
    assert spec.stack == TestApp.Infra
    assert spec.app == :web
    assert TestApp.Accounts in spec.domains
    assert TestApp.Billing in spec.domains
    assert TestApp.Accounts.User in spec.resources
    assert TestApp.Billing.Invoice in spec.resources

    # Postgres extensions merged from Stack (:citext, :"uuid-ossp"),
    # AshExtensions (:citext from User.email :ci_string), and
    # auto-discovered custom Spark extension TestApp.CustomSearchExtension (:pg_trgm)
    pg = Spec.get(spec, :postgres, :db)
    assert pg.attributes.version == "16"
    assert pg.attributes.extensions == [:citext, :pg_trgm, :"uuid-ossp"]

    # Provenance for :citext explains BOTH stack declaration and User :ci_string attribute
    citext_sources = Spec.explain_postgres_extension(spec, :db, :citext)

    assert Enum.any?(citext_sources, fn %Provenance{} = p ->
             p.resource == TestApp.Accounts.User and
               p.extension == AshInfra.Intent.AshExtensions and
               p.reason =~ "CiString"
           end)

    assert Enum.any?(citext_sources, fn %Provenance{} = p ->
             p.stack == TestApp.Infra and p.extension == AshInfra.Stack
           end)

    # Provenance for :pg_trgm comes from auto-discovered AshInfra.Intent extension on Invoice
    pg_trgm_sources = Spec.explain_postgres_extension(spec, :db, :pg_trgm)

    assert [
             %Provenance{
               resource: TestApp.Billing.Invoice,
               extension: TestApp.CustomSearchExtension,
               reason: "full-text trigram search enabled"
             }
           ] = pg_trgm_sources

    # Bucket provenance includes both stack and Invoice resource
    bucket_sources = Spec.explain(spec, :bucket, :uploads)
    assert Enum.any?(bucket_sources, &(&1.stack == TestApp.Infra))
    assert Enum.any?(bucket_sources, &(&1.resource == TestApp.Billing.Invoice))

    # Secret provenance merges stack declaration and Invoice usage
    secret = Spec.get(spec, :secret, :stripe_secret_key)
    assert secret.attributes.env == "STRIPE_SECRET_KEY"
    assert secret.attributes.source == :varlock
    assert Enum.any?(secret.sources, &(&1.resource == TestApp.Billing.Invoice))

    # Custom intent passed via opts[:intents]
    metrics = Spec.get(spec, :custom, :metrics_sink)
    assert metrics.attributes.protocol == :otlp
    assert [%Provenance{extension: TestApp.ExtraMetricsIntent}] = metrics.sources
  end

  test "AshInfra.Inspect.format/1 produces a readable explainable report" do
    report = AshInfra.Inspect.format(TestApp.Infra)

    assert report =~ "AshInfra Spec (schema v1)"
    assert report =~ "TestApp.Infra"
    assert report =~ "uploads"
    assert report =~ "TestApp.Billing.Invoice"
    assert report =~ "TestApp.Accounts.User"
    assert report =~ "Ash.Type.CiString"
    assert report =~ "pg_trgm"
    assert report =~ "STRIPE_SECRET_KEY"
  end

  test "preserves explicit database: targets on requires_postgres_extension even when another postgres DB is declared first (S5)" do
    code = """
    defmodule AshInfra.MultiDbDomain do
      use Ash.Domain, validate_config_inclusion?: false

      resources do
        resource AshInfra.MultiDbResource
      end
    end

    defmodule AshInfra.MultiDbResource do
      use Ash.Resource,
        domain: AshInfra.MultiDbDomain,
        data_layer: Ash.DataLayer.Ets,
        extensions: [AshInfra.Resource]

      attributes do
        uuid_primary_key :id
        attribute :email, :ci_string, public?: true
      end

      infra do
        requires_postgres_extension :pg_trgm, database: :db
        requires_postgres_extension :hstore
      end
    end

    defmodule AshInfra.MultiDbStack do
      use AshInfra.Stack

      app :web do
        domains [AshInfra.MultiDbDomain]
      end

      postgres :analytics do
        version "16"
      end

      postgres :db do
        version "16"
      end
    end
    """

    Code.compile_string(code)

    spec = AshInfra.spec(AshInfra.MultiDbStack)

    analytics_pg = Spec.get(spec, :postgres, :analytics)
    db_pg = Spec.get(spec, :postgres, :db)

    # Untargeted requirements (:citext from :ci_string, :hstore without database:) go to primary (:analytics)
    assert analytics_pg.attributes.extensions == [:citext, :hstore]
    # Explicitly targeted requirement (`database: :db`) stays on :db
    assert db_pg.attributes.extensions == [:pg_trgm]
  end
end
