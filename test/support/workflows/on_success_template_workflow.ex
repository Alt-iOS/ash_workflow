defmodule AshWorkflowTest.OnSuccessTemplateWorkflow do
  use Ash.Resource,
    domain: AshWorkflowTest.Domain,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshWorkflow, AshOban]

  workflow do
    step :submitting do
      action :submit

      on_success :accepted,
        when: expr(^context(:outcome) == :accepted and sponsor.name == "Direct")

      on_success :polling, when: expr(^context(:outcome) == :processing)
      on_success :rejected, when: expr(^arg(:force_reject) == true)
      on_success :escalated, when: expr(^actor(:role) == :admin)
      on_success :fallback
    end

    step :accepted, terminal: true
    step :polling, terminal: true
    step :rejected, terminal: true
    step :escalated, terminal: true
    step :fallback, terminal: true
  end

  code_interface do
    define :create
  end

  actions do
    defaults [:read]

    create :create do
      accept [:title, :sponsor_id]
    end

    update :submit do
      require_atomic? false
      argument :force_reject, :boolean, default: false

      change fn changeset, _context ->
        Ash.Changeset.before_transaction(changeset, fn changeset ->
          case changeset.data.title do
            "accepted" -> Ash.Changeset.put_context(changeset, :outcome, :accepted)
            "processing" -> Ash.Changeset.put_context(changeset, :outcome, :processing)
            _ -> changeset
          end
        end)
      end
    end
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :title, :string, public?: true
  end

  relationships do
    belongs_to :sponsor, AshWorkflowTest.Reviewer, public?: true
  end
end
