defmodule AshWorkflowTest.AggregateOnSuccessWorkflow do
  @moduledoc """
  Automatic step whose `on_success` reads an aggregate the record the action
  runs on was not loaded with.

  screening ──(screen)──→ activated   (when sponsor_name == "Direct")
                        → compliance
  """

  use Ash.Resource,
    domain: AshWorkflowTest.Domain,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshWorkflow, AshOban]

  workflow do
    step :screening do
      action :screen
      on_success :activated, when: expr(sponsor_name == "Direct")
      on_success :compliance
    end

    step :activated, terminal: true
    step :compliance, terminal: true
  end

  code_interface do
    define :create
  end

  actions do
    defaults [:read]

    create :create do
      accept [:sponsor_id]
    end

    update :screen do
      require_atomic? false
    end
  end

  attributes do
    uuid_v7_primary_key :id
  end

  relationships do
    belongs_to :sponsor, AshWorkflowTest.Reviewer, public?: true
  end

  aggregates do
    first :sponsor_name, :sponsor, :name
  end
end
