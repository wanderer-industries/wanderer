defmodule WandererAppWeb.MapsLive do
  use WandererAppWeb, :live_view

  alias Phoenix.LiveView.AsyncResult
  alias WandererApp.Map.Maintenance

  require Logger

  @map_view_options [
    %{mode: :compact, value: "compact", label: "Compact cards", icon: "hero-queue-list-solid"},
    %{mode: :cards, value: "cards", label: "Compact table", icon: "hero-list-bullet-solid"}
  ]

  @pubsub_client Application.compile_env(:wanderer_app, :pubsub_client)

  @map_transfer_tabs [
    %{id: "export", label: "Export", operation: :export, icon: "hero-document-arrow-down-solid"},
    %{id: "import", label: "Import", operation: :import, icon: "hero-document-arrow-up-solid"}
  ]

  defp map_view_options, do: @map_view_options
  defp map_transfer_tabs, do: @map_transfer_tabs

  defp sort_maps(maps, visits) do
    Enum.sort_by(maps, fn map ->
      {-Map.get(visits, map.slug, 0), String.downcase(map.name), map.name, map.id}
    end)
  end

  attr :restrict_maps_creation?, :boolean, required: true

  defp maps_empty_state(assigns) do
    ~H"""
    <section
      id="maps-empty-state"
      aria-labelledby="maps-empty-title"
      class="flex min-h-full items-center justify-center py-8"
    >
      <div class="w-full max-w-md rounded-lg border border-dashed border-orange-300/25 bg-neutral-900/60 px-8 py-10 text-center">
        <span
          class="mx-auto flex size-14 items-center justify-center rounded-xl bg-orange-300/10 text-orange-200"
          aria-hidden="true"
        >
          <.icon name="hero-map" class="size-7" />
        </span>
        <h2 id="maps-empty-title" class="mt-5 text-lg font-semibold text-neutral-100">
          No maps yet
        </h2>
        <p :if={not @restrict_maps_creation?} class="mt-2 text-sm leading-6 text-neutral-400">
          Create your first map to start mapping systems and connections.
        </p>
        <p :if={@restrict_maps_creation?} class="mt-2 text-sm leading-6 text-neutral-400">
          Ask a map administrator to give you access to an existing map.
        </p>
        <.link
          :if={not @restrict_maps_creation?}
          id="create-first-map"
          patch={~p"/maps/new"}
          class="mt-6 inline-flex h-9 items-center justify-center gap-2 rounded border border-orange-300/40 bg-orange-300/15 px-4 text-sm font-semibold text-orange-200 transition-colors hover:border-orange-200/60 hover:bg-orange-300/25 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-orange-300"
        >
          <.icon name="hero-plus-solid" class="size-4 shrink-0" />
          <span>New Map</span>
        </.link>
      </div>
    </section>
    """
  end

  @impl true
  def mount(
        _params,
        _session,
        %{assigns: %{current_user: current_user}} = socket
      )
      when not is_nil(current_user) and is_connected?(socket) do
    Maintenance.subscribe()

    {:ok, active_characters} =
      WandererApp.Api.Character.active_by_user(%{user_id: current_user.id})

    user_characters =
      active_characters
      |> Enum.map(&map_character/1)
      |> Enum.reject(&is_nil/1)

    {:ok,
     socket
     |> assign(
       characters: user_characters,
       map_subscriptions_enabled?: WandererApp.Env.map_subscriptions_enabled?(),
       webhooks_enabled?: WandererApp.Env.webhooks_enabled?(),
       restrict_maps_creation?: WandererApp.Env.restrict_maps_creation?(),
       map_view_mode: :compact,
       map_visits: %{},
       maintenance_revision: 0,
       acls: [],
       assigned_acls: [],
       location: nil,
       is_version_valid?: false
     )
     |> assign_async(:maps, fn ->
       load_maps(current_user)
     end)}
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       characters: [],
       location: nil,
       is_version_valid?: false,
       map_view_mode: :compact,
       map_visits: %{},
       maintenance_revision: 0,
       restrict_maps_creation?: WandererApp.Env.restrict_maps_creation?()
     )}
  end

  @impl true
  def handle_params(params, url, socket) when is_connected?(socket) do
    {:noreply,
     socket
     |> assign(:is_connected?, true)
     |> apply_action(socket.assigns.live_action, params, url)}
  end

  @impl true
  def handle_params(_params, _url, socket) do
    {:noreply, socket |> assign(:is_connected?, false)}
  end

  defp apply_action(socket, :index, _params, _url) do
    socket
    |> assign(:active_page, :maps)
    |> assign(:page_title, "Maps")
  end

  defp apply_action(socket, :create, _params, url) do
    allow_map_creation()
    |> case do
      true ->
        socket
        |> assign(:active_page, :maps)
        |> assign(:uri, URI.parse(url) |> Map.put(:path, ~p"/"))
        |> assign(:page_title, "Maps - Create")
        |> assign(:available_scopes, available_scopes())
        |> assign(
          active_create_tab: "common",
          selected_access_list_ids: [],
          saved_access_list_ids: [],
          assigned_acls: [],
          marked_access_list_ids: [],
          access_list_search: "",
          access_list_search_focused: false
        )
        |> assign(
          :form,
          AshPhoenix.Form.for_create(WandererApp.Api.Map, :new,
            forms: [
              auto?: true
            ],
            prepare_source: fn form ->
              form
              # Default to wormholes scope for new maps
              |> Map.put("scopes", [:wormholes])
            end
          )
        )
        |> load_access_lists()

      _ ->
        socket
        |> push_patch(to: ~p"/maps")
    end
  end

  defp apply_action(socket, :edit, %{"slug" => map_slug}, _url) do
    socket |> push_patch(to: ~p"/maps/#{map_slug}/settings")
  end

  defp apply_action(
         %{assigns: %{current_user: current_user}} = socket,
         :settings,
         %{"slug" => map_slug} = _params,
         url
       )
       when not is_nil(current_user) do
    WandererApp.Maps.check_user_can_edit_map(map_slug, current_user)
    |> case do
      {:ok, map} ->
        {:ok, options_form_data} = WandererApp.MapRepo.options_to_form_data(map)

        socket
        |> assign(:active_page, :maps)
        |> assign(:page_title, "Maps - Settings")
        |> assign(:map_slug, map_slug)
        |> assign(:map_id, map.id)
        |> assign(:public_api_key, map.public_api_key)
        |> assign(:sse_enabled, map.sse_enabled)
        |> assign_sse_enablement_status(map.id)
        |> assign(:map, map)
        |> assign(
          show_settings?: true,
          maintenance_enabled?: Maintenance.enabled?(map.id),
          maintenance_busy?: Maintenance.busy?(map.id),
          is_topping_up?: false,
          active_settings_tab: "common",
          is_adding_subscription?: false,
          selected_subscription: nil,
          options_form: options_form_data |> to_form()
        )
        |> assign_common_form(map, url)
        |> subscribe_to_discord_status(map.id)

      _ ->
        socket
        |> put_flash(:error, "You don't have an access.")
        |> push_navigate(to: ~p"/maps")
    end
  end

  # Subscribed here rather than inside Maps.MapNotificationsComponent: a
  # live_component runs in this process, so it cannot receive messages itself,
  # and it is unmounted every time the user leaves the Notifications tab — which
  # would leak a fresh subscription on each visit. Doing it once per settings
  # page keeps the subscription tied to the page's own lifetime.
  defp subscribe_to_discord_status(socket, map_id) do
    topic = WandererApp.Api.MapDiscordNotification.status_topic(map_id)

    cond do
      not socket.assigns.webhooks_enabled? ->
        socket

      socket.assigns[:discord_status_topic] == topic ->
        socket

      true ->
        # handle_params can re-run for the same LiveView (push_patch back to
        # settings), so drop the previous subscription before taking a new one.
        if previous = socket.assigns[:discord_status_topic] do
          Phoenix.PubSub.unsubscribe(WandererApp.PubSub, previous)
        end

        Phoenix.PubSub.subscribe(WandererApp.PubSub, topic)
        assign(socket, :discord_status_topic, topic)
    end
  end

  defp allow_map_creation(),
    do: not WandererApp.Env.restrict_maps_creation?() || WandererApp.Cache.take("create_map_once")

  @impl true
  def handle_event("set-default", %{"id" => id}, socket) do
    send_update(LiveSelect.Component, options: socket.assigns.characters, id: id)

    {:noreply, socket}
  end

  def handle_event("set-map-view", %{"mode" => mode}, socket) do
    map_view_mode =
      case mode do
        "compact" -> :compact
        _ -> :cards
      end

    {:noreply, assign(socket, map_view_mode: map_view_mode)}
  end

  def handle_event("set-map-recency", %{"visits" => visits}, socket) when is_map(visits) do
    visits =
      Map.filter(visits, fn {slug, timestamp} ->
        is_binary(slug) && is_integer(timestamp) && timestamp > 0
      end)

    {:noreply, assign(socket, map_visits: visits)}
  end

  def handle_event("set-map-recency", _params, socket), do: {:noreply, socket}

  def handle_event("toggle-maintenance", %{"enabled" => enabled}, socket)
      when enabled in ["true", "false"] do
    case WandererApp.Maps.check_user_can_edit_map(
           socket.assigns.map_slug,
           socket.assigns.current_user
         ) do
      {:ok, map} ->
        result =
          if enabled == "true", do: Maintenance.enable(map.id), else: Maintenance.disable(map.id)

        socket =
          assign(socket,
            maintenance_enabled?: Maintenance.enabled?(map.id),
            maintenance_busy?: Maintenance.busy?(map.id)
          )

        case result do
          :ok ->
            {:noreply, socket}

          {:error, :busy} ->
            {:noreply,
             put_flash(socket, :error, "Wait for the current maintenance operation to finish.")}

          _ ->
            {:noreply,
             put_flash(
               socket,
               :error,
               "Could not change maintenance mode. The map remains paused."
             )}
        end

      _ ->
        {:noreply, put_flash(socket, :error, "Map administrator access is required.")}
    end
  end

  def handle_event("generate-map-api-key", _params, socket) do
    new_api_key = UUID.uuid4()

    map = WandererApp.Api.Map.by_id!(socket.assigns.map_id)

    {:ok, _updated_map} =
      WandererApp.Api.Map.update_api_key(map, %{public_api_key: new_api_key})

    {:noreply, assign(socket, public_api_key: new_api_key)}
  end

  def handle_event("toggle-sse", _params, socket) do
    new_sse_enabled = not socket.assigns.sse_enabled
    map = socket.assigns.map

    case WandererApp.Api.Map.toggle_sse(map, %{sse_enabled: new_sse_enabled}) do
      {:ok, updated_map} ->
        {:noreply, assign(socket, sse_enabled: new_sse_enabled, map: updated_map)}

      {:error, %Ash.Error.Invalid{errors: errors}} ->
        error_message =
          errors
          |> Enum.map(fn error -> Map.get(error, :message, "Unknown error") end)
          |> Enum.join(", ")

        {:noreply, put_flash(socket, :error, error_message)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to update SSE setting")}
    end
  end

  @impl true
  def handle_event(
        "live_select_change",
        %{"id" => id, "text" => _text} = _change_event,
        socket
      ) do
    # This handler is for ACL live_select component
    send_update(LiveSelect.Component, options: socket.assigns.acls, id: id)

    {:noreply, socket}
  end

  def handle_event("validate", %{"form" => form} = _params, socket) do
    # Process scopes from checkbox form data
    scopes = parse_scopes_from_form(form)

    form =
      AshPhoenix.Form.validate(
        socket.assigns.form,
        form
        |> maybe_put_create_access_lists(
          socket.assigns.live_action,
          socket.assigns[:selected_access_list_ids] || []
        )
        |> Map.put("scopes", scopes)
        |> Map.put(
          "only_tracked_characters",
          (form["only_tracked_characters"] || "false") |> String.to_existing_atom()
        )
      )

    {:noreply, socket |> assign(form: form)}
  end

  def handle_event(
        "reset_common_settings",
        _params,
        %{assigns: %{map_slug: map_slug, current_user: current_user}} = socket
      ) do
    case WandererApp.Maps.check_user_can_edit_map(map_slug, current_user) do
      {:ok, map} ->
        {:noreply, assign_common_form(socket, map, ~p"/maps/#{map_slug}/settings")}

      _ ->
        {:noreply, put_flash(socket, :error, "Failed to reset map settings")}
    end
  end

  def handle_event(
        "create",
        %{"form" => form},
        %{assigns: %{current_user: current_user}} = socket
      )
      when not is_nil(current_user) do
    # Process scopes from checkbox form data
    scopes = parse_scopes_from_form(form)

    form =
      form
      |> Map.put("scopes", scopes)
      |> Map.put("acls", socket.assigns.selected_access_list_ids)

    case WandererApp.Api.Map.new(form) do
      {:ok, new_map} ->
        :telemetry.execute([:wanderer_app, :map, :created], %{count: 1})
        maybe_create_default_acl(form, new_map)

        # Reload maps synchronously to avoid timing issues with flash messages
        {:ok, %{maps: maps}} = load_maps(current_user)

        {:noreply,
         socket
         |> put_flash(
           :info,
           "Map '#{new_map.name}' created successfully with slug '#{new_map.slug}'"
         )
         |> assign(:maps, AsyncResult.ok(maps))
         |> push_patch(to: ~p"/maps")}

      {:error, %Ash.Error.Invalid{errors: errors}} ->
        # Check for slug uniqueness constraint violation
        slug_error =
          Enum.find(errors, fn error ->
            case error do
              %{field: :slug} -> true
              %{message: message} when is_binary(message) -> String.contains?(message, "unique")
              _ -> false
            end
          end)

        error_message =
          if slug_error do
            "A map with this name already exists. The system will automatically adjust the name if needed. Please try again."
          else
            errors
            |> Enum.map(fn error ->
              field = Map.get(error, :field, "field")
              message = Map.get(error, :message, "validation error")
              "#{field}: #{message}"
            end)
            |> Enum.join(", ")
          end

        Logger.warning("Map creation failed",
          form: form,
          errors: inspect(errors),
          slug_error: slug_error != nil
        )

        {:noreply,
         socket
         |> put_flash(:error, "Failed to create map: #{error_message}")
         |> assign(error: error_message, active_create_tab: "common")}

      {:error, %{errors: errors}} ->
        error_message =
          errors
          |> Enum.map(fn error ->
            "#{Map.get(error, :message, "Field validation error")}"
          end)
          |> Enum.join(", ")

        {:noreply,
         socket
         |> put_flash(:error, "Failed to create map: #{error_message}")
         |> assign(error: error_message, active_create_tab: "common")}

      {:error, error} ->
        Logger.error("Unexpected error creating map",
          form: form,
          error: inspect(error)
        )

        {:noreply,
         socket
         |> put_flash(:error, "Failed to create map. Please try again.")
         |> assign(error: error, active_create_tab: "common")}
    end
  end

  def handle_event("open_audit", %{"data" => slug}, socket),
    do:
      {:noreply,
       socket
       |> push_navigate(to: ~p"/#{slug}/audit?period=1H&activity=all")}

  def handle_event("open_characters", %{"data" => slug}, socket),
    do:
      {:noreply,
       socket
       |> push_navigate(to: ~p"/#{slug}/characters")}

  def handle_event("open_settings", %{"data" => slug}, socket) do
    {:noreply,
     socket
     |> push_patch(to: ~p"/maps/#{slug}/settings")}
  end

  @impl true
  def handle_event("change_settings_tab", %{"tab" => "public_api" = tab}, socket) do
    {:noreply,
     socket
     |> assign(active_settings_tab: tab)
     |> assign_sse_enablement_status(socket.assigns.map_id)}
  end

  def handle_event("change_settings_tab", %{"tab" => tab}, socket),
    do: {:noreply, assign(socket, active_settings_tab: tab)}

  def handle_event("change_create_tab", %{"tab" => tab}, socket)
      when tab in ["common", "access_lists"] do
    {:noreply, assign(socket, active_create_tab: tab)}
  end

  def handle_event(
        "filter_access_lists",
        %{"access_list_search" => %{"query" => query}},
        socket
      ) do
    {:noreply, assign(socket, :access_list_search, query)}
  end

  def handle_event("focus_access_list_search", _params, socket) do
    {:noreply, assign(socket, :access_list_search_focused, true)}
  end

  def handle_event("blur_access_list_search", _params, socket) do
    {:noreply, assign(socket, :access_list_search_focused, false)}
  end

  def handle_event("add_access_list", %{"id" => access_list_id}, socket) do
    available? = Enum.any?(socket.assigns.acls, &(&1.id == access_list_id))

    selected_ids =
      cond do
        access_list_id in socket.assigns.selected_access_list_ids ->
          socket.assigns.selected_access_list_ids

        available? ->
          socket.assigns.selected_access_list_ids ++ [access_list_id]

        true ->
          socket.assigns.selected_access_list_ids
      end

    {:noreply,
     assign(socket,
       selected_access_list_ids: selected_ids,
       access_list_search: "",
       access_list_search_focused: false
     )}
  end

  def handle_event("toggle_access_list_selection", %{"id" => access_list_id}, socket) do
    assigned? = access_list_id in socket.assigns.selected_access_list_ids
    marked_ids = socket.assigns.marked_access_list_ids

    marked_ids =
      cond do
        access_list_id in marked_ids -> List.delete(marked_ids, access_list_id)
        assigned? -> marked_ids ++ [access_list_id]
        true -> marked_ids
      end

    {:noreply, assign(socket, :marked_access_list_ids, marked_ids)}
  end

  def handle_event(
        "toggle_all_access_lists",
        %{"ids" => access_list_ids},
        socket
      ) do
    assigned_ids =
      (socket.assigns.assigned_acls ++ socket.assigns.acls)
      |> Enum.map(& &1.id)
      |> MapSet.new()

    visible_ids =
      access_list_ids
      |> String.split(",", trim: true)
      |> Enum.filter(&MapSet.member?(assigned_ids, &1))

    all_visible_marked? =
      visible_ids != [] and
        Enum.all?(visible_ids, &(&1 in socket.assigns.marked_access_list_ids))

    marked_ids =
      if all_visible_marked? do
        socket.assigns.marked_access_list_ids -- visible_ids
      else
        Enum.uniq(socket.assigns.marked_access_list_ids ++ visible_ids)
      end

    {:noreply, assign(socket, :marked_access_list_ids, marked_ids)}
  end

  def handle_event("delete_selected_access_lists", _params, socket) do
    selected_ids =
      socket.assigns.selected_access_list_ids -- socket.assigns.marked_access_list_ids

    {:noreply,
     assign(socket,
       selected_access_list_ids: selected_ids,
       marked_access_list_ids: []
     )}
  end

  def handle_event("reset_access_lists", _params, socket) do
    {:noreply,
     assign(socket,
       selected_access_list_ids: socket.assigns.saved_access_list_ids,
       marked_access_list_ids: [],
       access_list_search: "",
       access_list_search_focused: false
     )}
  end

  def handle_event(
        "save_access_lists",
        _params,
        %{assigns: %{map_slug: map_slug, current_user: current_user}} = socket
      ) do
    with {:ok, map} <- WandererApp.Maps.check_user_can_edit_map(map_slug, current_user),
         {:ok, map_with_acls} <- Ash.load(map, :acls),
         selected_ids <- socket.assigns.selected_access_list_ids,
         {:ok, updated_map} <-
           WandererApp.Api.Map.update_acls(map_with_acls, %{acls: selected_ids}) do
      track_map_acl_changes(map_with_acls, selected_ids, current_user)
      {:ok, %{maps: maps}} = load_maps(current_user)

      {:noreply,
       socket
       |> put_flash(:info, "Access lists saved")
       |> assign(:maps, AsyncResult.ok(maps))
       |> assign(:map, updated_map)
       |> assign_common_form(updated_map, ~p"/maps/#{updated_map.slug}/settings")
       |> push_patch(to: ~p"/maps")}
    else
      _error ->
        {:noreply, put_flash(socket, :error, "Failed to update access lists")}
    end
  end

  def handle_event("open_acl", %{"data" => id}, socket) do
    {:noreply,
     socket
     |> push_navigate(to: ~p"/access-lists/#{id}")}
  end

  def handle_event(
        "edit",
        %{"form" => form} = _params,
        %{assigns: %{map_slug: map_slug, current_user: current_user}} = socket
      ) do
    WandererApp.Maps.check_user_can_edit_map(map_slug, current_user)
    |> case do
      {:ok, map} ->
        # Successfully found the map, proceed with loading and updating
        {:ok, map_with_acls} = Ash.load(map, :acls)

        # Process scopes from checkbox form data
        scopes = parse_scopes_from_form(form)

        form =
          form
          |> Map.drop(["acls", "acls_text_input", "acls_empty_selection"])
          |> Map.put("scopes", scopes)
          |> Map.put(
            "only_tracked_characters",
            (form["only_tracked_characters"] || "false") |> String.to_existing_atom()
          )

        map_with_acls
        |> WandererApp.Api.Map.update(form)
        |> case do
          {:ok, updated_map} ->
            broadcast_map_settings_update(updated_map)

            if socket.assigns.live_action == :settings do
              {:ok, %{maps: maps}} = load_maps(current_user)

              {:noreply,
               socket
               |> put_flash(:info, "Map settings saved")
               |> assign(:maps, AsyncResult.ok(maps))
               |> assign(:map, updated_map)
               |> assign(:map_slug, updated_map.slug)
               |> assign_common_form(updated_map, ~p"/maps/#{updated_map.slug}/settings")
               |> push_patch(to: ~p"/maps")}
            else
              {:noreply, push_navigate(socket, to: ~p"/maps")}
            end

          {:error, error} ->
            {:noreply,
             socket
             |> put_flash(:error, "Failed to update map")
             |> assign(error: error)}
        end

      {:error, :multiple_results} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Multiple maps found with this identifier. Please contact support to resolve this issue."
         )
         |> push_navigate(to: ~p"/maps")}

      {:error, :not_found} ->
        {:noreply,
         socket
         |> put_flash(:error, "Map not found")
         |> push_navigate(to: ~p"/maps")}

      {:error, _reason} ->
        {:noreply,
         socket
         |> put_flash(:error, "Failed to load map. Please try again.")
         |> push_navigate(to: ~p"/maps")}
    end
  end

  def handle_event("delete", %{"data" => map_slug} = _params, socket) do
    WandererApp.Maps.check_user_can_delete_map(map_slug, socket.assigns.current_user)
    |> case do
      {:ok, map} ->
        # Successfully found the map, proceed with deletion
        deleted_map = WandererApp.Api.Map.mark_as_deleted!(map)

        Phoenix.PubSub.broadcast(
          WandererApp.PubSub,
          "maps:#{deleted_map.id}",
          :map_deleted
        )

        current_user = socket.assigns.current_user

        # Reload maps synchronously to avoid timing issues with flash messages
        {:ok, %{maps: maps}} = load_maps(current_user)

        {:noreply,
         socket
         |> assign(:maps, AsyncResult.ok(maps))
         |> push_patch(to: ~p"/maps")}

      {:error, :multiple_results} ->
        # Multiple maps found with this slug - data integrity issue
        # Reload maps synchronously
        {:ok, %{maps: maps}} = load_maps(socket.assigns.current_user)

        {:noreply,
         socket
         |> put_flash(
           :error,
           "Multiple maps found with this identifier. Please contact support to resolve this issue."
         )
         |> assign(:maps, AsyncResult.ok(maps))}

      {:error, :not_found} ->
        # Map not found
        # Reload maps synchronously
        {:ok, %{maps: maps}} = load_maps(socket.assigns.current_user)

        {:noreply,
         socket
         |> put_flash(:error, "Map not found or already deleted")
         |> assign(:maps, AsyncResult.ok(maps))
         |> push_patch(to: ~p"/maps")}

      {:error, _reason} ->
        # Other error
        # Reload maps synchronously
        {:ok, %{maps: maps}} = load_maps(socket.assigns.current_user)

        {:noreply,
         socket
         |> put_flash(:error, "Failed to delete map. Please try again.")
         |> assign(:maps, AsyncResult.ok(maps))}
    end
  end

  def handle_event(
        "update_options",
        options_form,
        %{assigns: %{map_id: map_id, map: map}} = socket
      ) do
    options =
      options_form
      |> Map.take([
        "layout",
        "store_custom_labels",
        "show_linked_signature_id",
        "show_linked_signature_id_temp_name",
        "show_temp_system_name",
        "restrict_offline_showing",
        "allowed_copy_for",
        "allowed_paste_for"
      ])

    {:ok, updated_map} = WandererApp.MapRepo.update_options(map, options)

    @pubsub_client.broadcast(
      WandererApp.PubSub,
      "maps:#{map_id}",
      {:options_updated, map_id, options}
    )

    {:noreply, socket |> assign(map: updated_map, options_form: options_form)}
  end

  @impl true
  def handle_event("noop", _, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_event(_event, _, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_info(%{event: :maintenance_status, map_id: map_id}, socket) do
    socket =
      case socket.assigns[:maps] do
        %AsyncResult{ok?: true, result: maps} ->
          updated =
            Enum.map(maps, fn map ->
              if map.id == map_id,
                do: Map.put(map, :maintenance_enabled?, Maintenance.enabled?(map_id)),
                else: map
            end)

          assign(socket, :maps, AsyncResult.ok(updated))

        _ ->
          socket
      end

    socket =
      if socket.assigns[:map_id] == map_id do
        assign(socket,
          maintenance_enabled?: Maintenance.enabled?(map_id),
          maintenance_busy?: Maintenance.busy?(map_id),
          maintenance_revision: socket.assigns.maintenance_revision + 1
        )
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_info(
        {:start_map_import, component_id, map_id, document, user_id, character_id, options},
        socket
      ) do
    task =
      Task.Supervisor.async_nolink(WandererApp.Map.ImportTaskSupervisor, fn ->
        WandererApp.Map.Operations.Transfer.import(
          map_id,
          document,
          user_id,
          character_id,
          options
        )
      end)

    tasks =
      Map.put(socket.assigns[:import_tasks] || %{}, task.ref, %{
        component_id: component_id,
        map_id: map_id,
        pid: task.pid
      })

    {:noreply, assign(socket, :import_tasks, tasks)}
  end

  def handle_info({:DOWN, ref, :process, pid, _reason}, socket) do
    {task, tasks} = Map.pop(socket.assigns[:import_tasks] || %{}, ref)

    if task do
      Maintenance.release_import(task.map_id, pid)

      send_update(WandererAppWeb.Maps.MapSettings.MapContentsTransfer,
        id: task.component_id,
        import_result: {task.map_id, {:error, :transfer_failed}}
      )
    end

    {:noreply, assign(socket, :import_tasks, tasks)}
  end

  @impl true
  def handle_info(%{event: :map_imported, map_id: map_id}, socket) do
    if socket.assigns[:map_id] == map_id do
      case WandererApp.Maps.check_user_can_edit_map(
             socket.assigns.map_slug,
             socket.assigns.current_user
           ) do
        {:ok, map} ->
          {:ok, form_data} = WandererApp.MapRepo.options_to_form_data(map)

          {:noreply,
           socket
           |> assign(map: map, options_form: to_form(form_data))
           |> assign_common_form(map, ~p"/maps/#{map.slug}/settings")}

        _ ->
          {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  # A map, not a tuple: the {ref, result} clause below matches any two-element
  # tuple and would call Process.demonitor/2 on whatever it found there.
  def handle_info(%{event: :discord_notification_status, map_id: map_id}, socket) do
    send_update(WandererAppWeb.Maps.MapNotificationsComponent,
      id: "map-notifications",
      map_id: map_id,
      refresh_status: true
    )

    {:noreply, socket}
  end

  @impl true
  def handle_info(
        {_event, {:flash, type, message}},
        socket
      ) do
    {:noreply, socket |> put_flash(type, message)}
  end

  @impl true
  def handle_info(
        {ref, result},
        socket
      )
      when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    {task, tasks} = Map.pop(socket.assigns[:import_tasks] || %{}, ref)

    if task do
      send_update(WandererAppWeb.Maps.MapSettings.MapContentsTransfer,
        id: task.component_id,
        import_result: {task.map_id, result}
      )

      if match?({:ok, _}, result), do: send(self(), %{event: :map_imported, map_id: task.map_id})
    end

    {:noreply, assign(socket, :import_tasks, tasks)}
  end

  defp load_maps(current_user) do
    {:ok, maps} = WandererApp.Maps.get_available_maps(current_user)

    maps =
      maps
      |> Enum.sort_by(& &1.name, :asc)
      |> Enum.map(fn map ->
        map |> Ash.load!(:user_permissions, actor: current_user)
      end)
      |> Enum.map(fn map ->
        acls =
          map.acls
          |> Enum.map(fn acl -> acl |> Ash.load!(:members) end)

        {:ok, characters_count} =
          map.id
          |> WandererApp.MapCharacterSettingsRepo.get_tracked_by_map_all()
          |> case do
            {:ok, settings} ->
              {:ok,
               settings
               |> Enum.count()}

            _ ->
              {:ok, 0}
          end

        %{map | acls: acls}
        |> Map.put(:characters_count, characters_count)
        |> Map.put(:maintenance_enabled?, Maintenance.enabled?(map.id))
      end)

    {:ok, %{maps: maps}}
  end

  defp _get_acls_diff(acls, nil) do
    {[], acls}
  end

  defp _get_acls_diff(acls, new_acls) do
    removed_acls = acls -- new_acls
    added_acls = new_acls -- acls

    {added_acls, removed_acls}
  end

  defp track_map_acl_changes(map, selected_access_list_ids, current_user) do
    current_access_list_ids = Enum.map(map.acls, & &1.id)

    {added_access_list_ids, removed_access_list_ids} =
      _get_acls_diff(current_access_list_ids, selected_access_list_ids)

    Phoenix.PubSub.broadcast(
      WandererApp.PubSub,
      "maps:#{map.id}",
      {:map_acl_updated, map.id, added_access_list_ids, removed_access_list_ids}
    )

    {:ok, tracked_characters} =
      WandererApp.Maps.get_tracked_map_characters(map.id, current_user)

    first_tracked_character_id = tracked_characters |> Enum.map(& &1.id) |> List.first()

    Enum.each(added_access_list_ids, fn access_list_id ->
      track_map_acl_event(
        :map_acl_added,
        access_list_id,
        map.id,
        current_user.id,
        first_tracked_character_id
      )
    end)

    Enum.each(removed_access_list_ids, fn access_list_id ->
      track_map_acl_event(
        :map_acl_removed,
        access_list_id,
        map.id,
        current_user.id,
        first_tracked_character_id
      )
    end)
  end

  defp broadcast_map_settings_update(map) do
    map_update = Map.take(map, [:name, :owner_id, :scope, :scopes])

    Phoenix.PubSub.broadcast(
      WandererApp.PubSub,
      "maps:#{map.id}",
      {:map_settings_updated, map.id, map_update}
    )
  end

  defp track_map_acl_event(event, access_list_id, map_id, user_id, character_id) do
    WandererApp.User.ActivityTracker.track_map_event(event, %{
      character_id: character_id,
      user_id: user_id,
      map_id: map_id,
      acl_id: access_list_id
    })
  end

  defp maybe_create_default_acl(%{"create_default_acl" => "true"} = form, new_map) do
    {:ok, acl} =
      WandererApp.Api.AccessList.new(%{
        name: "#{new_map.name} ACL",
        description: "Default ACL for #{new_map.name}",
        owner_id: new_map.owner_id
      })

    access_list_ids =
      form
      |> Map.get("acls", [])
      |> List.insert_at(0, acl.id)
      |> Enum.uniq()

    {:ok, _} = WandererApp.Api.Map.update_acls(new_map, %{acls: access_list_ids})
  end

  defp maybe_create_default_acl(_form, _new_map), do: :ok

  defp assign_common_form(socket, map, url) do
    form_map =
      case Ash.load(map, [:owner, acls: :owner]) do
        {:ok, loaded_map} -> map_map(loaded_map)
        _ -> map_map(map)
      end
      |> maybe_initialize_scopes_from_legacy()

    selected_access_list_ids = Enum.map(form_map.acls, & &1.id)

    characters =
      [map_character(form_map.owner) | socket.assigns.characters]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    socket
    |> assign(:uri, URI.parse(url) |> Map.put(:path, ~p"/"))
    |> assign(:available_scopes, available_scopes())
    |> assign(:characters, characters)
    |> assign(:selected_access_list_ids, selected_access_list_ids)
    |> assign(:saved_access_list_ids, selected_access_list_ids)
    |> assign(:assigned_acls, form_map.acls)
    |> assign(:marked_access_list_ids, [])
    |> assign(:access_list_search, "")
    |> assign(:access_list_search_focused, false)
    |> assign(:form, AshPhoenix.Form.for_update(form_map, :update, forms: [auto?: true]))
    |> load_access_lists()
  end

  defp load_access_lists(socket) do
    {:ok, access_lists} = WandererApp.Acls.get_available_acls(socket.assigns.current_user)

    access_lists =
      case Ash.load(access_lists, :owner) do
        {:ok, loaded_access_lists} -> loaded_access_lists
        _ -> access_lists
      end

    socket |> assign(acls: access_lists |> Enum.map(&map_acl/1))
  end

  defp map_acl(%{name: name, id: id} = acl) do
    %{label: name, value: id, id: id, name: name, owner_name: acl_owner_name(acl)}
  end

  defp acl_owner_name(%{owner: %{name: name}}) when is_binary(name), do: name
  defp acl_owner_name(_acl), do: "Unknown owner"

  defp map_character(%{name: name, id: id, eve_id: eve_id} = _character) do
    %{label: name, value: id, id: id, eve_id: eve_id}
  end

  defp map_character(_character), do: nil

  defp map_map(%{acls: acls} = map) do
    map
    |> Map.put(:acls, acls |> Enum.map(&map_acl/1))
  end

  defp available_scopes do
    [
      %{value: "wormholes", label: "Wormholes", description: "J-space systems"},
      %{value: "hi", label: "High-Sec", description: "Security 0.5 - 1.0"},
      %{value: "low", label: "Low-Sec", description: "Security 0.1 - 0.4"},
      %{value: "null", label: "Null-Sec", description: "Security 0.0 and below"},
      %{value: "pochven", label: "Pochven", description: "Triglavian space"}
    ]
  end

  # Auto-initialize scopes from legacy scope setting if scopes is empty/nil
  defp maybe_initialize_scopes_from_legacy(%{scopes: scopes} = map)
       when is_list(scopes) and scopes != [] do
    # Scopes already set, don't override
    map
  end

  defp maybe_initialize_scopes_from_legacy(%{scope: scope} = map) do
    # Convert legacy scope to new scopes format
    scopes = legacy_scope_to_scopes(scope)
    Map.put(map, :scopes, scopes)
  end

  defp maybe_initialize_scopes_from_legacy(map) do
    # No scope field, default to wormholes
    Map.put(map, :scopes, [:wormholes])
  end

  # Convert legacy scope atom to new scopes list
  defp legacy_scope_to_scopes(:wormholes), do: [:wormholes]
  defp legacy_scope_to_scopes(:stargates), do: [:hi, :low, :null]
  defp legacy_scope_to_scopes(:none), do: []
  defp legacy_scope_to_scopes(:all), do: [:wormholes, :hi, :low, :null, :pochven]
  defp legacy_scope_to_scopes(_), do: [:wormholes]

  defp parse_scopes_from_form(form) do
    # Extract selected scopes from form data
    # Form sends scopes as "scopes" => %{"wormholes" => "true", "hi" => "true", ...}
    form
    |> Map.get("scopes", %{})
    |> case do
      scopes when is_map(scopes) ->
        scopes
        |> Enum.filter(fn {_key, value} -> value == "true" end)
        |> Enum.map(fn {key, _value} -> String.to_existing_atom(key) end)

      scopes when is_list(scopes) ->
        # Already a list of atoms/strings
        scopes
        |> Enum.map(fn
          scope when is_atom(scope) -> scope
          scope when is_binary(scope) -> String.to_existing_atom(scope)
        end)

      _ ->
        []
    end
  end

  defp maybe_put_create_access_lists(form, :create, selected_access_list_ids),
    do: Map.put(form, "acls", selected_access_list_ids)

  defp maybe_put_create_access_lists(form, _live_action, _selected_access_list_ids), do: form

  defp assign_sse_enablement_status(socket, map_id) do
    case WandererApp.Api.Map.sse_enablement_status(map_id) do
      :ok ->
        assign(socket, sse_can_enable: true, sse_unavailable_reason: nil)

      {:error, reason} ->
        assign(socket, sse_can_enable: false, sse_unavailable_reason: reason)
    end
  end

  # Helper function to get current scopes from form for checkbox state
  def get_current_scopes(form) do
    scopes = Phoenix.HTML.Form.input_value(form, :scopes) || []

    scopes
    |> Enum.map(fn
      scope when is_atom(scope) -> Atom.to_string(scope)
      scope when is_binary(scope) -> scope
    end)
  end
end
