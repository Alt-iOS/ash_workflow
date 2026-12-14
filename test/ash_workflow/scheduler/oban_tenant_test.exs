defmodule AshWorkflow.Scheduler.ObanTenantTest do
  @moduledoc """
  A record entering an automatic step on a resource with context multitenancy
  is queued under the tenant of the call that moved it, so the job can read it.
  """
  use AshWorkflowTest.EtsCase, async: true
  use Oban.Testing, repo: AshWorkflowTest.Repo, prefix: "public"

  alias AshWorkflowTest.TenantWorkflow, as: Workflow

  defp create!(tenant) do
    Workflow
    |> Ash.Changeset.for_create(:create, %{title: "Sale"}, tenant: tenant)
    |> Ash.create!()
  end

  test "the queued job carries the tenant" do
    record = create!("tenant_a")

    assert_enqueued(args: %{"primary_key" => %{"id" => record.id}, "tenant" => "tenant_a"})
  end

  test "the queued job takes the options the scheduler's job_opts gives its record" do
    create!("tenant_a")

    Workflow
    |> Ash.Changeset.for_create(:create, %{title: "Urgent"}, tenant: "tenant_a")
    |> Ash.create!()

    assert [0, 2] = all_enqueued(queue: :workflow) |> Enum.map(& &1.priority) |> Enum.sort()
  end

  test "the job runs the step inside that tenant" do
    record = create!("tenant_a")
    other = create!("tenant_b")

    assert %{success: 2, failure: 0, discard: 0} =
             Oban.drain_queue(queue: :workflow, with_recursion: true)

    assert Ash.get!(Workflow, record.id, tenant: "tenant_a").state == :submitted
    assert Ash.get!(Workflow, other.id, tenant: "tenant_b").state == :submitted
  end
end
