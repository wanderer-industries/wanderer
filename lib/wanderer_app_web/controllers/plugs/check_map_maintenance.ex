defmodule WandererAppWeb.Plugs.CheckMapMaintenance do
  @moduledoc "Returns 503 for map API requests while the map is unavailable for maintenance."
  import Plug.Conn
  alias WandererApp.Map.Maintenance

  def init(opts), do: opts

  # Import requires maintenance; its operation guard provides the explicit error.
  def call(
        %{method: "POST", path_info: ["api", "maps", _identifier, "import"]} = conn,
        _opts
      ),
      do: conn |> assign(:map_import?, true) |> fresh_context()

  # Lifecycle requests must remain available while ordinary map operations are blocked.
  def call(
        %{method: method, path_info: ["api", "maps", _identifier, "maintenance"]} = conn,
        _opts
      )
      when method in ["GET", "PUT", "DELETE"],
      do: conn |> assign(:map_maintenance_control?, true) |> fresh_context()

  def call(conn, _opts) do
    map_id = conn.assigns[:map_id] || get_in(conn.assigns, [:map, Access.key(:id)])

    if is_binary(map_id) do
      if Maintenance.enabled?(map_id) do
        conn |> unavailable() |> send_resp() |> halt()
      else
        generation = Maintenance.generation(map_id)
        # The request process owns this context until its response has been sent.
        Process.put({Maintenance, :generation, map_id}, generation)

        register_before_send(conn, fn conn ->
          if Maintenance.enabled?(map_id) or not Maintenance.current?(map_id, generation),
            do: unavailable(conn),
            else: conn
        end)
      end
    else
      conn
    end
  end

  defp fresh_context(conn) do
    Process.delete({Maintenance, :generation, conn.assigns[:map_id]})
    conn
  end

  defp unavailable(conn) do
    conn
    |> put_resp_content_type("application/json")
    |> resp(
      503,
      Jason.encode!(%{
        errors: [
          %{
            status: "503",
            code: "map_maintenance",
            title: "Map unavailable",
            detail: "Map data is unavailable while maintenance mode is enabled."
          }
        ]
      })
    )
  end
end
