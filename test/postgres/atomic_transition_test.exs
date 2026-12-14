defmodule AshWorkflowTest.Postgres.AtomicTransitionTest do
  @moduledoc """
  A transition whose routes read only the record's own attributes runs as one
  `UPDATE` over a query, each row taking the route it matches.
  """
  use AshWorkflowTest.DataCase

  alias AshWorkflowTest.Postgres.StaleTransitionWorkflow

  require Ash.Query

  defp submit(attrs),
    do: StaleTransitionWorkflow.submit!(Map.merge(%{candidate_name: "Some Candidate"}, attrs))

  defp states(records) do
    StaleTransitionWorkflow
    |> Ash.Query.filter(id in ^Enum.map(records, & &1.id))
    |> Ash.read!(authorize?: false)
    |> Map.new(&{&1.id, &1.state})
  end

  test "a bulk update over a query routes each row by its own attributes" do
    agency = submit(%{path_type: :agency})
    family = submit(%{path_type: :family})
    unset = submit(%{})

    assert %Ash.BulkResult{status: :success} =
             StaleTransitionWorkflow
             |> Ash.Query.filter(id in ^[agency.id, family.id, unset.id])
             |> Ash.bulk_update(:advance, %{},
               strategy: :atomic,
               authorize?: false,
               return_errors?: true
             )

    assert states([agency, family, unset]) == %{
             agency.id => :interviewing,
             family.id => :compliance,
             unset.id => :interviewing
           }
  end

  test "a row in a step that does not declare the transition fails the update" do
    waiting = submit(%{path_type: :agency})
    {:ok, moved} = Ash.update(submit(%{path_type: :agency}), %{}, action: :advance)

    assert %Ash.BulkResult{status: :error, errors: [error]} =
             StaleTransitionWorkflow
             |> Ash.Query.filter(id in ^[waiting.id, moved.id])
             |> Ash.bulk_update(:advance, %{},
               strategy: :atomic,
               authorize?: false,
               return_errors?: true
             )

    assert Exception.message(error) =~ "transition"
    assert states([waiting, moved]) == %{waiting.id => :screening, moved.id => :interviewing}
  end
end
