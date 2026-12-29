defmodule WandererAppWeb.MapMaintenanceAPIController do
  use WandererAppWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias OpenApiSpex.Schema
  alias WandererApp.Map.Maintenance
  alias WandererAppWeb.Schemas.{ApiSchemas, ResponseSchemas}

  @reload_timeout :timer.minutes(2)
  @parameters [
    map_identifier: [in: :path, type: :string, required: true, description: "Map UUID or slug"]
  ]
  @status_schema ApiSchemas.data_wrapper(%Schema{
                   type: :object,
                   properties: %{
                     enabled: %Schema{type: :boolean},
                     busy: %Schema{type: :boolean},
                     phase: %Schema{
                       type: :string,
                       enum: ["active", "stopping", "paused", "starting", "stop_failed"]
                     }
                   },
                   required: ["enabled", "busy", "phase"]
                 })
  @responses [
    ok: ResponseSchemas.ok(@status_schema, "Current maintenance status"),
    unauthorized: ResponseSchemas.unauthorized(),
    not_found: ResponseSchemas.not_found()
  ]
  @transition_responses @responses ++
                          [
                            conflict:
                              {"A maintenance operation is running", "application/json",
                               ApiSchemas.error_response()},
                            service_unavailable:
                              {"Transition failed or reload timed out", "application/json",
                               ApiSchemas.error_response()}
                          ]

  operation(:show,
    summary: "Get map maintenance status",
    tags: ["Map Maintenance"],
    parameters: @parameters,
    responses: @responses
  )

  @doc "GET /api/maps/{map_identifier}/maintenance returns enabled, busy and phase."
  def show(%{assigns: %{map_id: map_id}} = conn, _params), do: respond(conn, map_id)

  operation(:enable,
    summary: "Enable map maintenance",
    tags: ["Map Maintenance"],
    parameters: @parameters,
    responses: @transition_responses
  )

  @doc "PUT /api/maps/{map_identifier}/maintenance pauses and unloads the map."
  def enable(%{assigns: %{map_id: map_id}} = conn, _params) do
    case Maintenance.enable(map_id) do
      :ok -> respond(conn, map_id)
      error -> failure(conn, error)
    end
  end

  operation(:disable,
    summary: "Disable map maintenance",
    description: "Returns success after the map has been fully reloaded from the database.",
    tags: ["Map Maintenance"],
    parameters: @parameters,
    responses: @transition_responses
  )

  @doc "DELETE /api/maps/{map_identifier}/maintenance resumes after a full DB reload."
  def disable(%{assigns: %{map_id: map_id}} = conn, _params) do
    Maintenance.subscribe()

    result =
      try do
        deadline = System.monotonic_time(:millisecond) + @reload_timeout

        with :ok <- Maintenance.disable(map_id), do: await_resume(map_id, deadline)
      after
        Maintenance.unsubscribe()
      end

    case result do
      :ok -> respond(conn, map_id)
      error -> failure(conn, error)
    end
  end

  defp await_resume(map_id, deadline) do
    state = Maintenance.status(map_id)
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    cond do
      not state.enabled ->
        :ok

      state.phase != :starting or not is_pid(state.transition) or
          not Process.alive?(state.transition) ->
        {:error, :restart_failed}

      remaining == 0 ->
        {:error, :restart_timeout}

      true ->
        receive do
          %{event: :maintenance_status, map_id: ^map_id} -> await_resume(map_id, deadline)
        after
          remaining -> {:error, :restart_timeout}
        end
    end
  end

  defp respond(conn, map_id) do
    state = Maintenance.status(map_id)

    json(conn, %{
      data: %{enabled: state.enabled, busy: Maintenance.busy?(map_id), phase: state.phase}
    })
  end

  defp failure(conn, {:error, :busy}) do
    conn
    |> put_status(:conflict)
    |> json(%{code: "maintenance_busy", error: "A maintenance operation is already running."})
  end

  defp failure(conn, {:error, :restart_timeout}) do
    conn
    |> put_status(:service_unavailable)
    |> json(%{
      code: "maintenance_reload_timeout",
      error: "Map reload has not finished. Check maintenance status before retrying."
    })
  end

  defp failure(conn, _error) do
    conn
    |> put_status(:service_unavailable)
    |> json(%{
      code: "maintenance_transition_failed",
      error: "Maintenance transition failed. Check maintenance status and retry."
    })
  end
end
