defmodule AshWorkflowTest.PreciseTenantWorkflow do
  @moduledoc """
  A one-second deadline on a resource whose tenant is named by the context of
  each call, under `AshWorkflow.Scheduler.Precise`.

      waiting ──(nudge, 1s after deadline_from)──▶ escalated
  """

  use Ash.Resource,
    domain: AshWorkflowTest.Domain,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshWorkflow]

  workflow do
    scheduler AshWorkflow.Scheduler.Precise

    step :waiting do
      transition :resolve, to: :done

      timeout :nudge, fire_after: {1, :seconds}, field: :deadline_from, transition_to: :escalated
    end

    step :done, terminal: true
    step :escalated, terminal: true
  end

  actions do
    defaults [:read]

    create :create do
      primary? true
      accept [:deadline_from]
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :deadline_from, :utc_datetime_usec, public?: true
  end
end
