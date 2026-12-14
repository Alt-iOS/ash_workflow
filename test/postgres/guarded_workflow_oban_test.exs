defmodule AshWorkflowTest.Postgres.GuardedWorkflowObanTest do
  @moduledoc """
  `default_policies?`, `where`, a timeout's `action` beside `transition_to`,
  `on_error_action` and the scheduler's `stream_with`, through real Oban
  triggers on `AshWorkflowTest.Postgres.GuardedWorkflow`.
  """
  use AshWorkflowTest.DataCase

  import Ecto.Query

  alias AshWorkflowTest.Postgres.GuardedWorkflow, as: Workflow
  alias AshWorkflowTest.Repo
  alias AshWorkflowTest.SystemActor

  @actor %SystemActor{reason: "guarded"}

  defp open!(attrs) do
    Workflow
    |> Ash.Changeset.for_create(:open, Map.put_new(attrs, :title, "Sale"))
    |> Ash.create!(authorize?: false)
  end

  defp set_columns(record, values) do
    {1, _} =
      Repo.update_all(
        from(r in "guarded_workflows", where: r.id == type(^record.id, :binary_id)),
        set: values
      )

    record
  end

  defp drain!, do: Oban.drain_queue(queue: :workflow, with_recursion: true)

  defp run!(trigger) do
    AshOban.schedule_and_run_triggers({Workflow, trigger})
    assert %{failure: 0, discard: 0} = drain!()
  end

  defp reload(record), do: Ash.get!(Workflow, record.id, authorize?: false)

  defp committed!(attrs \\ %{}) do
    record = open!(attrs)
    drain!()
    assert reload(record).state == :committed
    record
  end

  defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds, :second)

  describe "default_policies? false" do
    test "adds no catch-all allow" do
      refute Workflow
             |> Ash.Policy.Info.policies()
             |> Enum.any?(fn policy ->
               policy.bypass? != true and
                 Enum.any?(policy.policies, &(&1.check_module == Ash.Policy.Check.Static))
             end)
    end

    test "an action no policy covers is forbidden" do
      assert {:error, %Ash.Error.Forbidden{}} =
               Workflow
               |> Ash.Changeset.for_create(:open, %{title: "Sale"}, actor: @actor)
               |> Ash.create()
    end

    test "a transition answers to the resource's own policy" do
      record = committed!()

      assert {:error, %Ash.Error.Forbidden{}} =
               record
               |> reload()
               |> Ash.Changeset.for_update(:settle, %{}, actor: %SystemActor{reason: "other"})
               |> Ash.update()

      assert %{state: :settled} =
               record
               |> reload()
               |> Ash.Changeset.for_update(:settle, %{}, actor: @actor)
               |> Ash.update!()
    end

    test "an action the scheduler runs is forbidden to a caller" do
      record = committed!(%{lapses_at: ago(3_600)})

      for action <- [:lapse, :remind] do
        assert {:error, %Ash.Error.Forbidden{}} =
                 record
                 |> reload()
                 |> Ash.Changeset.for_update(action, %{}, actor: @actor)
                 |> Ash.update()
      end
    end

    test "the scheduler still runs the workflow's own actions" do
      assert %{state: :committed} = committed!() |> reload()
    end
  end

  describe "where on a step" do
    test "holds the record in the step until the expression is true" do
      record = open!(%{held: true})

      AshOban.schedule_and_run_triggers(Workflow)
      assert %{failure: 0, discard: 0} = drain!()
      assert reload(record).state == :syncing

      set_columns(record, held: false)
      AshOban.schedule_and_run_triggers(Workflow)
      assert %{failure: 0, discard: 0} = drain!()
      assert reload(record).state == :committed
    end
  end

  describe "on_error_action" do
    test "moves the failed record with the named action and hands it the error" do
      record = open!(%{should_fail: true})
      assert %{failure: 0, discard: 0} = drain!()

      assert %{state: :failed, failure: failure, state_entered_at: entered_at} = reload(record)
      assert DateTime.compare(entered_at, record.state_entered_at) == :gt
      assert failure =~ "sync failed"
    end

    test "is the action the step's work names, and no action is generated" do
      work = Workflow |> AshWorkflow.Info.scheduled_work() |> Enum.find(&(&1.step == :syncing))

      assert work.on_error == :fail
      refute Ash.Resource.Info.action(Workflow, :__on_error_syncing)
    end

    test "AshWorkflow.Scheduler.execute/3 hands the action the error too" do
      record = open!(%{should_fail: true, held: true})
      work = Workflow |> AshWorkflow.Info.scheduled_work() |> Enum.find(&(&1.step == :syncing))

      assert {:ok, %{state: :failed, failure: failure}} =
               AshWorkflow.Scheduler.execute(work, record, authorize?: false)

      assert failure =~ "sync failed"
    end
  end

  describe "a timeout with an action and transition_to" do
    test "runs the action's changes in the update that moves the record" do
      record = committed!(%{lapses_at: ago(3_600)})

      run!(:__timeout_trigger_committed_lapse)

      assert %{state: :draft, released: true, lapses_at: nil} = reload(record)
      refute Ash.Resource.Info.action(Workflow, :__timeout_committed_lapse)
    end

    test "where holds it back" do
      record = committed!(%{lapses_at: ago(3_600), lapsable: false})

      run!(:__timeout_trigger_committed_lapse)

      assert %{state: :committed, released: false} = reload(record)
    end

    test "does not fire before the instant" do
      record = committed!(%{lapses_at: DateTime.add(DateTime.utc_now(), 1, :hour)})

      run!(:__timeout_trigger_committed_lapse)

      assert reload(record).state == :committed
    end
  end

  describe "where on an every" do
    test "holds it back until the expression is true" do
      record = committed!(%{reminding: false})
      set_columns(record, state_entered_at: ago(86_400))

      run!(:__every_trigger_committed_remind)
      assert reload(record).reminders == 0

      set_columns(record, reminding: true)
      run!(:__every_trigger_committed_remind)
      assert reload(record).reminders == 1
    end
  end

  describe "trigger" do
    test "its options are set on every generated trigger" do
      assert Workflow |> AshOban.Info.oban_triggers() |> Enum.all?(& &1.trigger_once?)
    end
  end

  describe "stream_with" do
    test "reaches every generated trigger, with the batch size ash_oban needs beside it" do
      triggers = AshOban.Info.oban_triggers(Workflow)

      assert length(triggers) == 3
      assert Enum.all?(triggers, &(&1.stream_with == :full_read and &1.stream_batch_size == 250))
    end

    test "is :keyset unless the scheduler is given one" do
      assert AshWorkflowTest.Postgres.ActorScheduledWorkflow
             |> AshOban.Info.oban_triggers()
             |> Enum.all?(&(&1.stream_with == :keyset))
    end
  end
end
