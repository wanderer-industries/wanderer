defmodule WandererAppWeb.Plugs.AssignMapOwner do
  import Plug.Conn

  alias WandererApp.Map.Operations

  def init(opts), do: opts

  # Lifecycle requests only need the map and owner resolved by API-key authentication.
  def call(%{assigns: %{map_maintenance_control?: true}} = conn, _opts), do: conn

  # Import authentication already resolved the actual owner. Resolving tracked/main
  # character settings here would write defaults while the map is paused.
  def call(
        %{assigns: %{map_import?: true, current_character: %{id: id, user_id: user_id}}} = conn,
        _opts
      ) do
    conn |> assign(:owner_character_id, id) |> assign(:owner_user_id, user_id)
  end

  def call(conn, _opts) do
    map_id = conn.assigns[:map_id]

    case Operations.get_owner_character_id(map_id) do
      {:ok, %{id: char_id, user_id: user_id}} ->
        conn
        |> assign(:owner_character_id, char_id)
        |> assign(:owner_user_id, user_id)

      _ ->
        conn
        |> assign(:owner_character_id, nil)
        |> assign(:owner_user_id, nil)
    end
  end
end
