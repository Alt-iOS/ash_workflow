defmodule AshWorkflow.Scheduler.PreciseTenantTest do
  @moduledoc """
  On a resource with context multitenancy, `AshWorkflow.Scheduler.Precise`
  fires a deadline inside the tenant its record was written in: the timer armed
  by the state change carries that tenant, and the recovery sweep reads once
  per tenant `:list_tenants` returns.
  """
  use ExUnit.Case, async: false

  alias Ash.DataLayer.Ets
  alias AshWorkflow.Scheduler.Precise.Timeline
  alias AshWorkflowTest.PreciseTenantWorkflow, as: Workflow

  @tenants ["tenant_a", "tenant_b", "tenant_c"]

  setup do
    on_exit(fn -> Enum.each(@tenants, &Ets.stop(Workflow, &1)) end)
  end

  defp create!(tenant, deadline_ms_ago) do
    Workflow
    |> Ash.Changeset.for_create(
      :create,
      %{deadline_from: DateTime.add(DateTime.utc_now(), -deadline_ms_ago, :millisecond)},
      tenant: tenant
    )
    |> Ash.create!()
  end

  defp start_timeline(opts) do
    start_supervised!({Timeline, Keyword.merge([resources: [Workflow]], opts)})
  end

  defp state(record, tenant), do: Ash.get!(Workflow, record.id, tenant: tenant).state

  defp await(record, tenant, expected, tries \\ 200) do
    cond do
      state(record, tenant) == expected -> :ok
      tries == 0 -> {:timeout, state(record, tenant)}
      true -> Process.sleep(10) && await(record, tenant, expected, tries - 1)
    end
  end

  test "a timer armed by a state change fires in the tenant of that change" do
    start_timeline(look_ahead_ms: 60_000)

    record = create!("tenant_a", 800)

    assert :ok = await(record, "tenant_a", :escalated)
  end

  test "the sweep recovers deadlines in every listed tenant and no other" do
    in_a = create!("tenant_a", 5_000)
    in_b = create!("tenant_b", 5_000)
    in_c = create!("tenant_c", 5_000)

    start_timeline(look_ahead_ms: 50, list_tenants: fn -> ["tenant_a", "tenant_b"] end)

    assert :ok = await(in_a, "tenant_a", :escalated)
    assert :ok = await(in_b, "tenant_b", :escalated)
    assert state(in_c, "tenant_c") == :waiting
  end

  test "a tenant list that raises costs one sweep, not the timeline" do
    in_a = create!("tenant_a", 5_000)

    timeline = start_timeline(look_ahead_ms: 50, list_tenants: {__MODULE__, :raising, []})

    Process.sleep(150)

    assert Process.alive?(timeline)
    assert state(in_a, "tenant_a") == :waiting
  end

  def raising, do: raise("no tenants today")
end
