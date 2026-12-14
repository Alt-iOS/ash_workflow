defmodule AshWorkflowTest.ActorRequiredDomain do
  @moduledoc false
  use Ash.Domain

  resources do
    resource AshWorkflowTest.ActorRequiredRouteWorkflow
  end

  authorization do
    require_actor? true
  end
end

defmodule AshWorkflowTest.ActorRequiredRouteWorkflow do
  @moduledoc """
  Routes that read an aggregate, in a domain that refuses a call naming no
  actor.

  screening ──(screen)──→ review      (when sponsor_name == "Direct")
                        → compliance
  review ──(refer)──→ activated       (when sponsor_name == "Direct")
  """

  use Ash.Resource,
    domain: AshWorkflowTest.ActorRequiredDomain,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshWorkflow, AshOban]

  workflow do
    step :screening do
      action :screen
      on_success :review, when: expr(sponsor_name == "Direct")
      on_success :compliance
    end

    step :review do
      transition :refer do
        route :activated, when: expr(sponsor_name == "Direct")
      end
    end

    step :activated, terminal: true
    step :compliance, terminal: true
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
