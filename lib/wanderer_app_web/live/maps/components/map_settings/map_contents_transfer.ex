defmodule WandererAppWeb.Maps.MapSettings.MapContentsTransfer do
  use WandererAppWeb, :live_component

  alias WandererApp.Map.Operations.Transfer
  alias WandererApp.Map.Operations.Transfer.Options
  alias WandererAppWeb.Maps.MapSettings.SettingsSeparator

  @operation_titles %{import: "Map import", export: "Map export"}
  @section_labels %{
    include_system_metadata: "System details",
    include_signatures: "Signatures",
    include_structures: "Structures",
    include_default_settings: "Default UI settings"
  }
  @option_sections Enum.map(Options.sections(), fn {key, label} ->
                     {key, Map.get(@section_labels, key, label)}
                   end)

  @count_labels [
    systems: "Systems",
    connections: "Connections",
    signatures: "Signatures",
    comments: "Comments",
    structures: "Structures",
    hubs: "Route hubs",
    map_settings: "Map configuration",
    default_settings: "Default user settings"
  ]
  @visibility_options [
    {"Visible and hidden systems", "all"},
    {"Visible systems only", "visible"},
    {"Hidden systems only", "invisible"}
  ]

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       options: Options.defaults(),
       option_sections: @option_sections,
       operation: :import,
       visibility_options: @visibility_options,
       count_labels: @count_labels,
       pending_import: nil,
       import_filename: nil,
       pending_counts: %{},
       message: nil,
       error: nil
     )}
  end

  @impl true
  def update(%{import_result: {_map_id, result}}, socket) do
    {:noreply, socket} = finish_import(result, socket)
    {:ok, socket}
  end

  def update(%{uploaded_file: params}, socket) do
    {:noreply, socket} = with_admin(socket, fn _map -> preview_import(params, socket) end)
    {:ok, socket}
  end

  def update(assigns, socket), do: {:ok, assign(socket, assigns)}

  @impl true
  def handle_event(event, params, socket) do
    with_admin(socket, fn map -> handle_transfer_event(event, params, map, socket) end)
  end

  defp with_admin(socket, callback) do
    case WandererApp.Maps.check_user_can_edit_map(
           socket.assigns.map_slug,
           socket.assigns.current_user
         ) do
      {:ok, map} ->
        callback.(map)

      _ ->
        {:noreply,
         assign(socket,
           pending_import: nil,
           import_filename: nil,
           pending_counts: %{},
           error: "Map administrator access is required."
         )}
    end
  end

  defp handle_transfer_event(
         "options",
         _params,
         _map,
         %{assigns: %{operation: :import, pending_import: nil}} = socket
       ),
       do: {:noreply, socket}

  defp handle_transfer_event("options", params, _map, socket) do
    options = Options.normalize(params["transfer"] || params)

    {:noreply,
     assign(socket,
       options: options,
       pending_counts: preview_counts(socket.assigns.pending_import, options)
     )}
  end

  defp handle_transfer_event("export-map", _params, map, socket) do
    case Transfer.export(map.id, socket.assigns.options) do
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
        {:noreply, assign(socket, error: "Failed to export the map.", message: nil)}
    end
  end

  defp handle_transfer_event("preview-import", _params, _map, socket), do: invalid_file(socket)

  defp handle_transfer_event("import-file-error", %{"code" => "too_large"}, _map, socket),
    do: invalid_file(socket, "Map import file must not exceed 10 MiB.")

  defp handle_transfer_event("import-file-error", _params, _map, socket), do: invalid_file(socket)

  defp handle_transfer_event("cancel-import", _params, _map, socket),
    do: {:noreply, assign(socket, pending_import: nil, import_filename: nil, pending_counts: %{})}

  defp handle_transfer_event("confirm-import", _params, map, socket) do
    import_document(map, socket.assigns.pending_import, socket)
  end

  defp preview_import(%{"data" => data} = params, socket) do
    case Transfer.normalize_document(data) do
      {:ok, document} ->
        {:noreply,
         assign(socket,
           pending_import: document,
           import_filename: import_filename(params),
           pending_counts: preview_counts(document, socket.assigns.options),
           error: nil,
           message: nil
         )}

      {:error, {:unsupported_version, version}} ->
        invalid_file(socket, "Unsupported map export version: #{inspect(version)}.")

      _ ->
        invalid_file(socket)
    end
  end

  defp import_document(_map, nil, socket), do: invalid_file(socket)

  defp import_document(map, document, socket) do
    user = socket.assigns.current_user

    cond do
      not WandererApp.Map.Maintenance.enabled?(map.id) ->
        {:noreply,
         assign(socket, error: "Enable Maintenance mode in Common settings before importing.")}

      WandererApp.Map.Maintenance.busy?(map.id) ->
        {:noreply, assign(socket, error: "A maintenance operation is already running.")}

      true ->
        case WandererApp.Api.Character.active_by_user(%{user_id: user.id}) do
          {:ok, [character | _]} ->
            send(
              self(),
              {:start_map_import, socket.assigns.id, map.id, document, user.id, character.id,
               socket.assigns.options}
            )

            {:noreply, assign(socket, error: nil, message: "Importing map data...")}

          _ ->
            {:noreply, assign(socket, error: "An active character is required to import a map.")}
        end
    end
  end

  defp finish_import({:ok, stats}, socket) do
    summary =
      @count_labels
      |> Enum.filter(fn {key, _label} -> Map.get(stats, key, 0) > 0 end)
      |> Enum.map_join(", ", fn {key, label} -> "#{stats[key]} #{String.downcase(label)}" end)

    message =
      if summary == "",
        do: "The selected data is already present. Nothing changed.",
        else: "Imported #{summary}."

    {:noreply,
     assign(socket,
       pending_import: nil,
       import_filename: nil,
       pending_counts: %{},
       error: nil,
       message: message
     )}
  end

  defp finish_import({:error, :maintenance_required}, socket),
    do:
      {:noreply,
       assign(socket, error: "Enable Maintenance mode in Common settings before importing.")}

  defp finish_import({:error, :busy}, socket),
    do: {:noreply, assign(socket, error: "A maintenance operation is already running.")}

  defp finish_import(_error, socket),
    do:
      {:noreply,
       assign(socket,
         error: "Map import failed. The database changes were rolled back.",
         message: nil
       )}

  defp import_filename(%{"filename" => name}) when is_binary(name) and name != "", do: name
  defp import_filename(_params), do: nil

  defp preview_counts(nil, _options), do: %{}

  defp preview_counts(document, options) do
    {:ok, counts} = Transfer.preview(document, options)
    counts
  end

  defp invalid_file(
         socket,
         message \\ "Select a valid map export (version 1, version 2 or a legacy settings file)."
       ) do
    {:noreply,
     assign(socket,
       pending_import: nil,
       import_filename: nil,
       pending_counts: %{},
       message: nil,
       error: message
     )}
  end

  @impl true
  def render(assigns) do
    map_id = Map.get(assigns, :map_id)
    maintenance_enabled? = WandererApp.Map.Maintenance.enabled?(map_id)
    maintenance_busy? = WandererApp.Map.Maintenance.busy?(map_id)

    assigns =
      assigns
      |> assign(:maintenance_enabled?, maintenance_enabled?)
      |> assign(:maintenance_busy?, maintenance_busy?)
      |> assign(:section_title, Map.fetch!(@operation_titles, assigns.operation))
      |> assign(
        :upload_token,
        WandererAppWeb.MapImportController.upload_token(
          map_id,
          assigns.current_user.id,
          assigns.id
        )
      )
      |> assign(
        :import_locked,
        assigns.operation == :import and
          (is_nil(assigns.pending_import) or not maintenance_enabled? or maintenance_busy?)
      )
      |> assign(
        :options_form,
        to_form(%{"system_visibility" => assigns.options.system_visibility},
          as: "transfer",
          id: "#{assigns.id}-options"
        )
      )

    ~H"""
    <section
      id={@id}
      phx-hook="MapContentsTransfer"
      data-upload-url={~p"/maps/#{@map_slug}/import-file"}
      data-upload-token={@upload_token}
      data-max-file-bytes={WandererAppWeb.MapImportController.max_file_bytes()}
      class="flex min-w-0 flex-col gap-3"
    >
      <header class="min-w-0">
        <SettingsSeparator.separator label={@section_title} />
        <p :if={@operation == :export} class="mt-2 text-xs font-normal leading-5 opacity-70">
          Choose the content to include in a JSON backup.
        </p>
      </header>

      <div class="flex min-w-0 flex-col gap-3">
        <.action_panel
          :if={@operation == :import}
          selected={not is_nil(@pending_import)}
          icon={if @pending_import, do: "hero-check-circle-solid", else: "hero-document-arrow-up"}
          title={
            if @pending_import,
              do: @import_filename || "Map file selected",
              else: "Select a map export"
          }
          description={
            if @pending_import,
              do: "File loaded. Review the data below before applying it.",
              else: "JSON files, including older map exports."
          }
          notice={
            if not @maintenance_enabled?,
              do: "Enable Maintenance mode in Common settings to import map data."
          }
        >
          <.button
            type="button"
            data-import-map
            severity="warning"
            outlined={false}
            disabled={not @maintenance_enabled? or @maintenance_busy?}
          >
            <.icon name="hero-arrow-up-tray-solid" />
            <span>{if @pending_import, do: "Change file", else: "Import map"}</span>
          </.button>
        </.action_panel>

        <form phx-change="options" phx-target={@myself}>
          <fieldset
            disabled={@import_locked}
            class={[
              "flex min-w-0 flex-col gap-3",
              @import_locked && "opacity-60"
            ]}
          >
            <WandererAppWeb.Maps.MapSettings.SettingsSelect.select
              field={@options_form[:system_visibility]}
              label="Systems"
              options={@visibility_options}
            />
            <div class="grid grid-cols-1 gap-x-5 gap-y-1 sm:grid-cols-3">
              <.input
                :for={{key, label} <- @option_sections}
                type="checkbox"
                id={"#{@id}-#{key}"}
                name={"transfer[#{key}]"}
                label={label}
                checked={@options[key]}
              />
            </div>

            <.input
              :if={@operation == :import}
              type="checkbox"
              id={"#{@id}-overwrite"}
              name="transfer[overwrite_existing]"
              label="Update existing records"
              checked={@options.overwrite_existing}
            />
          </fieldset>
        </form>

        <div
          :if={@operation == :import}
          role="region"
          aria-label="Import summary"
          aria-disabled={@import_locked}
          class={[
            "flex flex-col gap-3 rounded border border-neutral-700 p-3",
            @import_locked && "opacity-60"
          ]}
        >
          <h4 class="text-[13px] font-medium">Import into {@map_slug}</h4>

          <dl class="grid grid-cols-2 gap-x-6 gap-y-1 text-xs">
            <div :for={{key, label} <- @count_labels} class="flex justify-between gap-3">
              <dt>{label}</dt>

              <dd>{@pending_counts[key] || 0}</dd>
            </div>
          </dl>

          <p class="text-xs font-normal leading-5 opacity-70">
            Selected map configuration and defaults apply to everyone using the map.
            <span :if={@options.overwrite_existing}>Matching records will be updated.</span>
            <span :if={not @options.overwrite_existing}>Existing records are preserved.</span>
          </p>

          <div class="flex flex-wrap justify-end gap-3">
            <.button
              type="button"
              phx-click="cancel-import"
              phx-target={@myself}
              disabled={@import_locked}
            >
              Cancel
            </.button>

            <.button
              type="button"
              phx-click="confirm-import"
              phx-target={@myself}
              phx-disable-with="Importing..."
              severity="warning"
              outlined={false}
              disabled={@import_locked}
            >
              <.icon name="hero-arrow-up-tray-solid" /> <span>Confirm import</span>
            </.button>
          </div>
        </div>

        <p :if={@message} role="status" class="text-[13px]">{@message}</p>

        <p :if={@error} role="alert" class="text-[13px]">{@error}</p>

        <.action_panel
          :if={@operation == :export}
          icon="hero-document-arrow-down"
          title="Download a map backup"
          description="Save the selected map content as a JSON file."
        >
          <.button type="button" phx-click="export-map" phx-target={@myself} outlined={false}>
            <.icon name="hero-arrow-down-tray-solid" /> <span>Export map</span>
          </.button>
        </.action_panel>
      </div>
    </section>
    """
  end

  attr :icon, :string, required: true
  attr :title, :string, required: true
  attr :description, :string, required: true
  attr :notice, :string, default: nil
  attr :selected, :boolean, default: false
  slot :inner_block, required: true

  defp action_panel(assigns) do
    ~H"""
    <div class={[
      "flex flex-wrap items-center gap-3 rounded border px-3 py-3 transition-colors",
      @selected &&
        "border-solid border-[var(--primary-color)] bg-[color-mix(in_srgb,var(--primary-color)_8%,transparent)]",
      not @selected && "border-dashed border-neutral-600"
    ]}>
      <.icon
        name={@icon}
        class={
          if @selected,
            do: "size-5 shrink-0 text-[color:var(--primary-color)]",
            else: "size-5 shrink-0 text-stone-400"
        }
      />
      <div class="min-w-0 flex-1">
        <p
          title={@title}
          class={[
            "truncate text-[13px]",
            @selected && "font-semibold text-[color:var(--primary-color)]",
            not @selected && "font-medium"
          ]}
        >
          {@title}
        </p>

        <p class="mt-0.5 text-xs font-normal leading-5 opacity-70">{@description}</p>

        <p :if={@notice} role="alert" class="mt-0.5 text-xs font-normal leading-5 text-red-400">
          {@notice}
        </p>
      </div>
      {render_slot(@inner_block)}
    </div>
    """
  end
end
