defmodule AshWorkflowTest.Postgres.GuardedWorkflow do
  @moduledoc """
  A workflow on a resource that declares every policy itself, covering the
  options an application with its own authorization and its own actions needs:

      syncing ──on_success──▶ committed ──(settle)──▶ settled
         │                       ╰─ lapses_at, :lapse ─▶ draft
         ╰──on_error, :fail──▶ failed

  * `default_policies? false` leaves out the catch-all allow, so `open` and
    `settle` are only what the policies below say.
  * `where` holds back the automatic step, the timeout and the `every` until
    the record's own flag allows them.
  * The `lapse` timeout names an action beside `transition_to`, so the action's
    own change runs in the update that moves the record.
  * `on_error_action` moves a failed record with `fail`, which stores the error.
  * `stream_with: :full_read` reaches every generated trigger.
  """

  use Ash.Resource,
    domain: AshWorkflowTest.Postgres.Domain,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshWorkflow, AshOban]

  postgres do
    table "guarded_workflows"
    repo(AshWorkflowTest.Repo)
  end

  workflow do
    default_policies?(false)

    scheduler {AshWorkflow.Scheduler.Oban,
               stream_with: :full_read,
               trigger: [trigger_once?: true],
               actor: %AshWorkflowTest.SystemActor{reason: "guarded"}}

    step :syncing do
      action :sync
      where expr(held == false)
      on_success :committed
      on_error :failed
      on_error_action(:fail)
    end

    step :committed do
      transition :settle, to: :settled

      timeout :lapse do
        fire_at :lapses_at
        action :lapse
        transition_to :draft
        where expr(lapsable == true)
      end

      every :remind, {1, :hours} do
        action :remind
        where expr(reminding == true)
      end
    end

    step :draft, terminal: true
    step :settled, terminal: true
    step :failed, terminal: true
  end

  actions do
    defaults [:read]

    create :open do
      accept [:title, :held, :should_fail, :lapsable, :reminding, :lapses_at]
    end

    update :sync do
      accept []
      require_atomic? false

      change fn changeset, _context ->
        if Ash.Changeset.get_attribute(changeset, :should_fail),
          do: Ash.Changeset.add_error(changeset, field: :title, message: "sync failed"),
          else: changeset
      end
    end

    update :fail do
      accept []
      require_atomic? false
      argument :error, :term

      change fn changeset, _context ->
        Ash.Changeset.change_attribute(
          changeset,
          :failure,
          changeset |> Ash.Changeset.get_argument(:error) |> Exception.message()
        )
      end
    end

    update :lapse do
      accept []
      change set_attribute(:lapses_at, nil)
      change set_attribute(:released, true)
    end

    update :remind do
      accept []
      change atomic_update(:reminders, expr(reminders + 1))
    end
  end

  policies do
    policy action_type(:read) do
      authorize_if actor_attribute_equals(:reason, "guarded")
    end

    policy action(:settle) do
      authorize_if actor_attribute_equals(:reason, "guarded")
    end
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :title, :string, allow_nil?: false, public?: true
    attribute :held, :boolean, allow_nil?: false, default: false, public?: true
    attribute :should_fail, :boolean, allow_nil?: false, default: false, public?: true
    attribute :lapsable, :boolean, allow_nil?: false, default: true, public?: true
    attribute :reminding, :boolean, allow_nil?: false, default: true, public?: true
    attribute :lapses_at, :utc_datetime_usec, public?: true
    attribute :released, :boolean, allow_nil?: false, default: false, public?: true
    attribute :reminders, :integer, allow_nil?: false, default: 0, public?: true
    attribute :failure, :string, public?: true
  end
end
