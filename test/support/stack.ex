defmodule TestApp.Infra do
  @moduledoc false
  use AshInfra.Stack

  app :web do
    https(true)
    port_env("PORT")
    domains([TestApp.Accounts, TestApp.Billing])
  end

  postgres :db do
    version("16")
    extensions([:citext, :"uuid-ossp"])
  end

  bucket :uploads do
    public(false)
    cors(true)
  end

  email :mail do
    domain "mail.example.com"
    transport(:https)
    from "billing@mail.example.com"
  end

  secret :stripe_secret_key do
    env("STRIPE_SECRET_KEY")
    required(true)
    source :varlock
  end

  secrets do
    required [:database_url]
  end
end
