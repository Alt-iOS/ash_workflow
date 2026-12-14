defmodule AshWorkflowTest.TenantWorkflow do
  @moduledoc """
  An automatic step on a resource whose tenant is named by the context of each
  call, not by an attribute, so nothing on the record says which tenant it
  belongs to.

      pending ──(submit)──▶ submitted
  """

  use Ash.Resource,
    domain: AshWorkflowTest.Domain,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshWorkflow, AshOban]

  workflow do
    scheduler {AshWorkflow.Scheduler.Oban, job_opts: &__MODULE__.job_opts/1}

    step :pending do
      action :submit
      on_success :submitted
    end

    step :submitted, terminal: true
  end

  actions do
    defaults [:read, create: [:title]]

    update :submit do
      accept []
    end
  end

  multitenancy do
    strategy :context
  end

  def job_opts(%{title: "Urgent"}), do: [priority: 0]
  def job_opts(_record), do: [priority: 2]

  attributes do
    uuid_v7_primary_key :id
    attribute :title, :string, allow_nil?: false, public?: true
  end
end
