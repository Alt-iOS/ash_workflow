defmodule AshWorkflow.Changes.ConditionalTransition do
  @moduledoc """
  An Ash change that evaluates conditional routes at runtime to determine the
  transition target.

  Routes are evaluated in order. The first route whose `when` expression matches
  wins. If no route matches, the changeset gets an error.

  Conditions are evaluated against the record as it was loaded, with the
  transition's accepted input applied on top, so a route can branch on a value
  the same call supplied:

      transition :decide do
        accept [:decision]
        route :approved, when: expr(decision == :approve)
        route :rejected, when: expr(decision == :reject)
      end

  Only the attributes named in `accept` are applied. An attribute written by
  one of the action's own changes is not, so a route still sees the state the
  record was in when the call arrived. That is what lets a transition decide
  "has anyone approved before this call?" while the same action records the
  current approver:

      transition :approve do
        route :approved, when: expr(not is_nil(first_approver_id))
        route :in_review, when: expr(is_nil(first_approver_id))
      end

  `first_approver_id` is set by a change on `:approve`, not accepted from the
  caller, so the first approver reads `nil` and loops back to `:in_review`.

  Calculations, aggregates and related fields a route references are loaded
  before the routes run, so a route can count related records:

      transition :approve do
        route :approved, when: expr(approvals_remaining <= 1)
        route :pending, when: expr(approvals_remaining > 1)
      end

  This differs from `AshWorkflow.Changes.ConditionalOnSuccess`, which applies
  every attribute the changeset carries. An automatic step has no caller
  supplying input, so the only thing its routes could branch on is what its
  action computed.

  `AshWorkflow.Info.transition_target/3` resolves routes the same way, so it
  previews where this change would send a record.

  When every route reads only attributes of the record that the call does
  not supply, the routes become one expression and the transition runs as an
  atomic update, which is what lets a bulk update over a query run a
  transition declared on more than one step. A row no route matches fails
  with `AshStateMachine.Errors.NoMatchingTransition`. No
  `[:ash_workflow, :route_evaluation]` event is emitted on that path, since
  the data layer picks the route.

  Used internally by the AddActions transformer for transitions with conditional
  routes. Not intended for direct use.
  """
  use Ash.Resource.Change

  alias AshStateMachine.Errors.NoMatchingTransition
  alias AshWorkflow.Routing
  alias AshWorkflow.Telemetry

  require Ash.Expr

  @impl true
  def change(changeset, opts, context) do
    routes = opts[:routes]
    transition_name = opts[:transition_name]
    accept = opts[:accept] || []

    Ash.Changeset.before_action(changeset, fn changeset ->
      case Routing.load_references(changeset.data, routes, load_opts(changeset, context)) do
        {:ok, loaded} ->
          # Only accepted input, not every pending change: a route must still see
          # the state before this call when one of the action's changes writes to it.
          record = Routing.with_input(loaded, changeset.attributes, accept)
          route(changeset, routes, record, transition_name)

        {:error, error} ->
          Ash.Changeset.add_error(changeset, error)
      end
    end)
  end

  @impl true
  def atomic(changeset, opts, _context) do
    routes = opts[:routes]
    accept = opts[:accept] || []

    if Enum.all?(routes, &own_attributes?(&1.when, changeset.resource, accept)) do
      state_attribute = AshStateMachine.Info.state_machine_state_attribute!(changeset.resource)
      {:atomic, %{state_attribute => target(routes, changeset, state_attribute)}}
    else
      {:not_atomic,
       "a route of transition :#{opts[:transition_name]} reads more than the record's own attributes"}
    end
  end

  defp own_attributes?(condition, resource, accept) do
    condition
    |> Routing.references(resource)
    |> Enum.all?(fn
      %Ash.Query.Ref{relationship_path: [], attribute: %Ash.Resource.Attribute{name: name}} ->
        name not in accept

      _ref ->
        false
    end)
  end

  # Each route carries the step it leaves, so a row in a step that does not
  # declare the transition matches none of them.
  defp target(routes, changeset, state_attribute) do
    no_match =
      Ash.Expr.expr(
        error(NoMatchingTransition, %{
          old_state: ^Ash.Expr.ref(state_attribute),
          action: ^changeset.action.name
        })
      )

    %{type: type, constraints: constraints} =
      Ash.Resource.Info.attribute(changeset.resource, state_attribute)

    routes
    |> Enum.reverse()
    |> Enum.reduce(no_match, fn route, otherwise ->
      Ash.Expr.expr(if ^route.when, do: type(^route.to, ^type, ^constraints), else: ^otherwise)
    end)
  end

  # Routing reads the record as the workflow sees it, not as the actor may.
  # The actor is still named, for a domain that requires one on every call.
  defp load_opts(changeset, context) do
    [
      domain: changeset.domain,
      tenant: changeset.tenant,
      actor: context.actor,
      authorize?: false
    ]
  end

  defp route(changeset, routes, record, transition_name) do
    result = Routing.match(routes, record, changeset.resource)

    emit_route_evaluation(result, changeset, routes, transition_name)

    case result do
      {:ok, target} ->
        AshStateMachine.transition_state(changeset, target)

      {:error, route, error} ->
        Ash.Changeset.add_error(
          changeset,
          "Route condition evaluation failed for transition :#{transition_name} " <>
            "(route to :#{route.to}): #{inspect(error)}"
        )

      :no_match ->
        Ash.Changeset.add_error(
          changeset,
          "No matching condition for transition :#{transition_name}. " <>
            "Record did not match any of the #{length(routes)} configured routes."
        )
    end
  end

  # Emitted whether or not a route matched, since a transition that matched
  # nothing is the case worth seeing on a dashboard: it fails the action.
  defp emit_route_evaluation(result, changeset, routes, transition_name) do
    state_attribute = AshStateMachine.Info.state_machine_state_attribute!(changeset.resource)

    Telemetry.route_evaluation(%{
      resource: changeset.resource,
      transition_name: transition_name,
      from_state: Map.get(changeset.data, state_attribute),
      matched_route: matched_route(result),
      routes_evaluated: length(routes)
    })
  end

  defp matched_route({:ok, target}), do: target
  defp matched_route(_no_match), do: nil
end
