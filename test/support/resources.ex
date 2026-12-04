defmodule TestApp.Accounts do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource TestApp.Accounts.User
  end
end

defmodule TestApp.Accounts.User do
  @moduledoc false
  use Ash.Resource,
    domain: TestApp.Accounts,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshInfra.Resource]

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id
    attribute :email, :ci_string, allow_nil?: false, public?: true
  end

  infra do
    uses_email(:mail, reason: "sends account verification emails")
  end

  actions do
    defaults [:read, create: [:email]]
  end
end

defmodule TestApp.Billing do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource TestApp.Billing.Invoice
  end
end

defmodule TestApp.Billing.Invoice do
  @moduledoc false
  use Ash.Resource,
    domain: TestApp.Billing,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshInfra.Resource, TestApp.CustomSearchExtension]

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id
    attribute :number, :string, allow_nil?: false, public?: true
    attribute :customer_email, :string, allow_nil?: false, public?: true
  end

  infra do
    uses_bucket(:uploads, access: [:read, :write], reason: "stores rendered PDF receipts")
    uses_email(:mail, reason: "emails customer invoice receipts")
    uses_secret(:stripe_secret_key, reason: "charges Stripe payment intents")
  end

  actions do
    defaults [:read, create: [:number, :customer_email]]

    action :issue_receipt, :map do
      argument :stack, :atom, allow_nil?: false
      argument :invoice_number, :string, allow_nil?: false
      argument :customer_email, :string, allow_nil?: false
      argument :body, :string, allow_nil?: false

      run fn input, _context ->
        stack = input.arguments.stack
        key = "receipts/#{input.arguments.invoice_number}.txt"

        bucket = AshInfra.bucket(stack, :uploads)
        email = AshInfra.email(stack, :mail)

        with :ok <- AshInfra.Bucket.put(bucket, key, input.arguments.body),
             {:ok, stored} <- AshInfra.Bucket.get(bucket, key),
             {:ok, listed} <- AshInfra.Bucket.list(bucket, prefix: "receipts/"),
             {:ok, delivery} <-
               AshInfra.Email.deliver(email, %{
                 to: input.arguments.customer_email,
                 subject: "Receipt #{input.arguments.invoice_number}",
                 text: stored
               }) do
          {:ok,
           %{
             key: key,
             stored: stored,
             listed: listed,
             adapter: bucket.adapter,
             email_adapter: email.adapter,
             delivery: delivery
           }}
        end
      end
    end
  end
end
