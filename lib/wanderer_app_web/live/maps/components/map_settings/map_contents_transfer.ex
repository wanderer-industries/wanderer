defmodule WandererAppWeb.Maps.MapSettings.MapContentsTransfer do
  use WandererAppWeb, :live_component

  alias WandererApp.Map.Operations.Transfer

  @impl true
  def mount(socket) do
    {:ok, assign(socket, include_signatures: true, pending_import: nil, message: nil, error: nil)}
  end

  @impl true
  def update(assigns, socket) do
    {:ok, assign(socket, assigns)}
  end

  @impl true
  def handle_event(event, params, socket) do
    case WandererApp.Maps.check_user_can_edit_map(
           socket.assigns.map_slug,
           socket.assigns.current_user
         ) do
      {:ok, map} ->
        handle_transfer_event(event, params, map, socket)

      _ ->
        {:noreply,
         assign(socket, pending_import: nil, error: "Map administrator access is required.")}
    end
  end

  defp handle_transfer_event("options", params, _map, socket) do
    {:noreply, assign(socket, include_signatures: params["include_signatures"] == "true")}
  end

  defp handle_transfer_event("export-map", _params, map, socket) do
    case Transfer.export(map.id, include_signatures: socket.assigns.include_signatures) do
      {:ok, document} ->
        {:noreply,
         socket
         |> assign(error: nil, message: nil)
         |> push_event("download-map-contents", %{
           id: socket.assigns.id,
           filename: "map_#{map.slug}_#{Date.utc_today()}.json",
           content: Jason.encode!(document, pretty: true)
         })}

      {:error, _} ->
        {:noreply, assign(socket, error: "Failed to export map contents.", message: nil)}
    end
  end

  defp handle_transfer_event("preview-import", %{"data" => document}, _map, socket) do
    case document do
      %{"version" => 1, "systems" => systems, "connections" => connections}
      when is_list(systems) and is_list(connections) ->
        if is_list(Map.get(document, "signatures", [])) do
          {:noreply, assign(socket, pending_import: document, error: nil, message: nil)}
        else
          invalid_file(socket)
        end

      _ ->
        invalid_file(socket)
    end
  end

  defp handle_transfer_event("import-file-error", _params, _map, socket), do: invalid_file(socket)

  defp handle_transfer_event("cancel-import", _params, _map, socket) do
    {:noreply, assign(socket, pending_import: nil)}
  end

  defp handle_transfer_event("confirm-import", _params, map, socket) do
    import_document(map, socket.assigns.pending_import, socket)
  end

  defp import_document(_map, nil, socket), do: invalid_file(socket)

  defp import_document(map, document, socket) do
    user = socket.assigns.current_user

    with {:ok, [character | _]} <- WandererApp.Api.Character.active_by_user(%{user_id: user.id}),
         {:ok, %{map: %WandererApp.Map{}}} <- WandererApp.Map.get_map_state(map.id),
         {:ok, stats} <-
           Transfer.import(map.id, document, user.id, character.id,
             include_signatures: socket.assigns.include_signatures
           ) do
      {:noreply,
       assign(socket,
         pending_import: nil,
         error: nil,
         message:
           "Added #{stats.systems} systems, #{stats.connections} connections and #{stats.signatures} signatures."
       )}
    else
      {:ok, []} ->
        {:noreply,
         assign(socket, error: "An active character is required to import map contents.")}

      _ ->
        {:noreply, assign(socket, pending_import: nil, error: "Failed to import map contents.")}
    end
  end

  defp invalid_file(socket) do
    {:noreply,
     assign(socket,
       pending_import: nil,
       message: nil,
       error: "Select a valid map contents export (version 1)."
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} phx-hook="MapContentsTransfer" class="flex flex-col gap-4">
      <div>
        <h3 class="text-sm font-medium">Map contents</h3>
        <p class="mt-1 text-sm opacity-70">
          Export all systems currently present on the map, saved connections and optional active signatures.
          Systems outside the current view are included. Previously removed systems are excluded.
          Import adds missing data and keeps existing systems' positions and attributes.
        </p>
      </div>

      <form phx-change="options" phx-target={@myself}>
        <label class="flex items-center gap-2 text-sm">
          <input type="checkbox" name="include_signatures" value="true" checked={@include_signatures} />
          Include signatures
        </label>
      </form>

      <div class="flex gap-2">
        <.button type="button" phx-click="export-map" phx-target={@myself}>
          <.icon name="hero-arrow-down-tray-solid" class="h-4 w-4" /> Export map
        </.button>
        <.button type="button" data-import-map disabled={not is_nil(@pending_import)}>
          <.icon name="hero-arrow-up-tray-solid" class="h-4 w-4" /> Import map
        </.button>
      </div>

      <div
        :if={@pending_import}
        role="alertdialog"
        aria-label="Confirm map import"
        class="flex flex-col gap-3"
      >
        <p class="text-sm">
          Import up to {length(@pending_import["systems"])} systems, {length(
            @pending_import["connections"]
          )} connections and {if @include_signatures,
            do: length(Map.get(@pending_import, "signatures", [])),
            else: 0} signatures into <strong>{@map_slug}</strong>?
          Existing systems keep their position and attributes. Changes affect everyone on this map
          and cannot be undone automatically.
        </p>
        <div class="flex gap-2">
          <.button
            type="button"
            phx-click="confirm-import"
            phx-target={@myself}
            phx-disable-with="Importing..."
          >
            Import
          </.button>
          <.button type="button" phx-click="cancel-import" phx-target={@myself}>
            Cancel
          </.button>
        </div>
      </div>

      <p :if={@message} role="status" class="text-sm">{@message}</p>
      <p :if={@error} role="alert" class="text-sm">{@error}</p>
    </section>
    """
  end
end
