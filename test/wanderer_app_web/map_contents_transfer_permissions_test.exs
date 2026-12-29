defmodule WandererAppWeb.MapContentsTransferPermissionsTest do
  use WandererApp.DataCase, async: false
  require Phoenix.LiveViewTest

  alias WandererAppWeb.MapCoreEventHandler
  alias WandererAppWeb.Maps.MapSettings.MapContentsTransfer

  @document %{"version" => 1, "systems" => [], "connections" => [], "signatures" => []}

  setup do
    owner_user = insert(:user)
    owner = insert(:character, %{user_id: owner_user.id})
    map = insert(:map, %{owner_id: owner.id})
    user = insert(:user)
    character = insert(:character, %{user_id: user.id})
    acl = insert(:access_list, %{owner_id: owner.id})
    insert(:map_access_list, %{map_id: map.id, access_list_id: acl.id})

    member =
      insert(:access_list_member, %{
        access_list_id: acl.id,
        eve_character_id: character.eve_id,
        role: :admin
      })

    {:ok, user} = WandererApp.Api.User.by_id(user.id, load: :characters)
    {:ok, socket} = MapContentsTransfer.mount(%Phoenix.LiveView.Socket{})

    {:ok, socket} =
      MapContentsTransfer.update(
        %{id: "map-transfer-test", map_id: map.id, map_slug: map.slug, current_user: user},
        socket
      )

    on_exit(fn -> Cachex.del(:map_maintenance_cache, map.id) end)
    %{socket: socket, member: member, map: map, user: user, character: character}
  end

  for role <- [:viewer, :member, :manager] do
    test "#{role} cannot transfer map contents through either entry point", context do
      role = unquote(role)
      {:ok, _} = WandererApp.Api.AccessListMember.update_role(context.member, %{role: role})

      for {event, params} <- [
            {"export-map", %{}},
            {"preview-import", %{"data" => @document}},
            {"confirm-import", %{}}
          ] do
        assert {:noreply, socket} =
                 MapContentsTransfer.handle_event(event, params, context.socket)

        assert socket.assigns.error == "Map administrator access is required."
        assert socket.assigns.pending_import == nil
        assert get_in(socket.private, [:live_temp, :push_events]) in [nil, []]
      end

      permissions =
        role |> WandererApp.Permissions.role_mask() |> WandererApp.Permissions.get_permissions()

      legacy_socket =
        Phoenix.Component.assign(%Phoenix.LiveView.Socket{}, %{
          map_id: context.map.id,
          current_user: context.user,
          has_tracked_characters?: true,
          main_character_id: context.character.id,
          user_permissions: permissions
        })

      assert {:reply, %{error: _}, ^legacy_socket} =
               MapCoreEventHandler.handle_ui_event("export_map_data", %{}, legacy_socket)

      assert {:reply, %{error: _}, ^legacy_socket} =
               MapCoreEventHandler.handle_ui_event(
                 "import_map_data",
                 %{"data" => @document},
                 legacy_socket
               )
    end
  end

  test "only a map administrator may toggle maintenance", context do
    {:ok, member} = WandererApp.Api.AccessListMember.update_role(context.member, %{role: :member})

    socket =
      Phoenix.Component.assign(
        %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, flash: %{}}},
        %{
          map_slug: context.map.slug,
          current_user: context.user
        }
      )

    assert {:noreply, _} =
             WandererAppWeb.MapsLive.handle_event(
               "toggle-maintenance",
               %{"enabled" => "true"},
               socket
             )

    refute WandererApp.Map.Maintenance.enabled?(context.map.id)
    {:ok, _} = WandererApp.Api.AccessListMember.update_role(member, %{role: :admin})

    assert {:noreply, enabled} =
             WandererAppWeb.MapsLive.handle_event(
               "toggle-maintenance",
               %{"enabled" => "true"},
               socket
             )

    assert enabled.assigns.maintenance_enabled?
  end

  test "a valid file cannot be confirmed outside maintenance", context do
    {:noreply, loaded} =
      preview_import(%{"data" => @document}, context.socket)

    {:noreply, blocked} = MapContentsTransfer.handle_event("confirm-import", %{}, loaded)
    assert blocked.assigns.error =~ "Enable Maintenance mode"
    refute_received {:start_map_import, _, _, _, _, _, _}
  end

  test "admin can export and preview a contents file", %{socket: socket} do
    assert {:noreply, exported} = MapContentsTransfer.handle_event("export-map", %{}, socket)
    assert exported.assigns.error == nil
    assert exported.private.live_temp[:push_events] != nil

    assert {:noreply, preview} =
             preview_import(%{"data" => @document}, socket)

    assert preview.assigns.pending_import["version"] == 1
    assert preview.assigns.pending_counts.systems == 0
  end

  test "file contents cannot be supplied through the former LiveView upload event", %{
    socket: socket
  } do
    assert {:noreply, rejected} =
             MapContentsTransfer.handle_event("preview-import", %{"data" => @document}, socket)

    assert rejected.assigns.pending_import == nil
    assert rejected.assigns.error
  end

  test "revoking admin access after preview blocks confirmation", %{
    socket: socket,
    member: member
  } do
    {:noreply, socket} =
      preview_import(%{"data" => @document}, socket)

    {:ok, _} = WandererApp.Api.AccessListMember.update_role(member, %{role: :member})

    assert {:noreply, denied} = MapContentsTransfer.handle_event("confirm-import", %{}, socket)
    assert denied.assigns.error == "Map administrator access is required."
    assert denied.assigns.pending_import == nil
  end

  test "admin can confirm an import from settings without opening the mapper", %{
    socket: socket,
    map: map
  } do
    assert :ok = WandererApp.Map.Maintenance.enable(map.id)

    {:noreply, socket} =
      preview_import(%{"data" => @document}, socket)

    assert {:noreply, imported} = MapContentsTransfer.handle_event("confirm-import", %{}, socket)
    assert imported.assigns.error == nil
    assert imported.assigns.pending_import != nil
    assert imported.assigns.message == "Importing map data..."
    assert_receive {:start_map_import, "map-transfer-test", map_id, @document, _, _, _}
    assert map_id == map.id

    assert {:ok, finished} =
             MapContentsTransfer.update(
               %{import_result: {map.id, {:ok, %{systems: 0}}}},
               imported
             )

    assert finished.assigns.pending_import == nil
    assert finished.assigns.message == "The selected data is already present. Nothing changed."
  end

  test "admin receives a validation error for a settings file", %{socket: socket} do
    assert {:noreply, result} =
             preview_import(
               %{"data" => %{"widgets" => []}},
               socket
             )

    assert result.assigns.pending_import == nil

    assert result.assigns.error ==
             "Select a valid map export (version 1, version 2 or a legacy settings file)."
  end

  test "preview responds to section and visibility options", %{socket: socket} do
    document = %{
      "version" => 2,
      "systems" => [
        %{"solar_system_id" => 30_000_142, "visible" => true},
        %{"solar_system_id" => 30_002_187, "visible" => false}
      ],
      "connections" => [%{"source" => 30_000_142, "target" => 30_002_187}],
      "signatures" => [%{"solar_system_id" => 30_000_142, "eve_id" => "ABC-123"}]
    }

    {:noreply, socket} =
      preview_import(%{"data" => document}, socket)

    assert socket.assigns.pending_counts.systems == 2
    assert socket.assigns.pending_counts.connections == 1

    {:noreply, socket} =
      MapContentsTransfer.handle_event(
        "options",
        %{
          "transfer" => %{
            "system_visibility" => "visible",
            "include_signatures" => "false",
            "overwrite_existing" => "true"
          }
        },
        socket
      )

    assert socket.assigns.pending_counts.systems == 1
    assert socket.assigns.pending_counts.connections == 0
    assert socket.assigns.pending_counts.signatures == 0
    assert socket.assigns.options.overwrite_existing
  end

  test "sections render the controls for their operation", context do
    for operation <- [:import, :export] do
      html =
        Phoenix.LiveViewTest.render_component(MapContentsTransfer,
          id: "transfer-#{operation}",
          map_slug: context.map.slug,
          current_user: context.user,
          operation: operation,
          pending_import: if(operation == :import, do: @document, else: nil)
        )

      assert html =~ "transfer[include_connections]"
      assert html =~ "transfer[include_signatures]"
      assert html =~ "transfer[system_visibility]"

      if operation == :import do
        assert html =~ "Update existing records"
        assert html =~ "data-import-map"
        refute html =~ "phx-click=\"export-map\""
      else
        assert html =~ "phx-click=\"export-map\""
        refute html =~ "Update existing records"
        refute html =~ "data-import-map"
      end
    end
  end

  test "export options stay independent of import selection", context do
    {:ok, export_socket} = MapContentsTransfer.mount(%Phoenix.LiveView.Socket{})

    {:ok, export_socket} =
      MapContentsTransfer.update(
        %{
          id: "independent-export",
          map_slug: context.map.slug,
          current_user: context.user,
          operation: :export
        },
        export_socket
      )

    {:noreply, import_socket} =
      preview_import(%{"data" => @document}, context.socket)

    {:noreply, export_socket} =
      MapContentsTransfer.handle_event(
        "options",
        %{
          "transfer" => %{
            "include_signatures" => "false",
            "system_visibility" => "invisible"
          }
        },
        export_socket
      )

    refute export_socket.assigns.options.include_signatures
    assert export_socket.assigns.options.system_visibility == "invisible"
    assert import_socket.assigns.options.include_signatures
    assert import_socket.assigns.options.system_visibility == "all"
    assert import_socket.assigns.pending_import != nil
    assert export_socket.assigns.pending_import == nil
  end

  test "import controls stay visible and unlock only for a valid file", context do
    render = fn socket ->
      Phoenix.LiveViewTest.render_component(MapContentsTransfer,
        id: "import-state-test",
        map_id: context.map.id,
        map_slug: context.map.slug,
        current_user: context.user,
        operation: :import,
        pending_import: socket.assigns.pending_import,
        pending_counts: socket.assigns.pending_counts,
        options: socket.assigns.options
      )
      |> Floki.parse_document!()
    end

    initial = render.(context.socket)
    assert length(Floki.find(initial, "fieldset[disabled]")) == 1
    assert length(Floki.find(initial, "input[type=checkbox]")) == 9
    assert length(Floki.find(initial, "button[phx-click=confirm-import][disabled]")) == 1
    assert length(Floki.find(initial, "[aria-label='Import summary']")) == 1
    assert Floki.find(initial, "button[phx-click=export-map]") == []

    {:noreply, unchanged} =
      MapContentsTransfer.handle_event(
        "options",
        %{
          "transfer" => %{"overwrite_existing" => "true"}
        },
        context.socket
      )

    assert unchanged.assigns.options == context.socket.assigns.options

    {:noreply, loaded} =
      preview_import(%{"data" => @document}, context.socket)

    still_locked = render.(loaded)
    assert length(Floki.find(still_locked, "button[phx-click=confirm-import][disabled]")) == 1
    assert :ok = WandererApp.Map.Maintenance.enable(context.map.id)
    ready = render.(loaded)
    assert Floki.find(ready, "fieldset[disabled]") == []
    assert Floki.find(ready, "button[phx-click=confirm-import][disabled]") == []

    assert length(Floki.find(initial, "input,select,button")) ==
             length(Floki.find(ready, "input,select,button"))

    {:noreply, cancelled} = MapContentsTransfer.handle_event("cancel-import", %{}, loaded)
    assert length(Floki.find(render.(cancelled), "fieldset[disabled]")) == 1

    {:noreply, invalid} =
      preview_import(%{"data" => %{}}, loaded)

    assert invalid.assigns.pending_import == nil
    assert length(Floki.find(render.(invalid), "button[phx-click=confirm-import][disabled]")) == 1
  end

  test "selected filename is shown and cleared with the import document", context do
    filename = "Тестовая карта <demo>.json"

    {:noreply, loaded} =
      preview_import(
        %{
          "data" => @document,
          "filename" => filename
        },
        context.socket
      )

    assert loaded.assigns.import_filename == filename

    html =
      Phoenix.LiveViewTest.render_component(MapContentsTransfer,
        id: "filename-test",
        map_slug: context.map.slug,
        current_user: context.user,
        pending_import: loaded.assigns.pending_import,
        import_filename: loaded.assigns.import_filename
      )

    assert html =~ "&lt;demo&gt;"
    assert html =~ "hero-check-circle-solid"
    assert html =~ "border-solid"
    assert filename in Floki.attribute(Floki.parse_document!(html), "p[title]", "title")

    {:noreply, cancelled} = MapContentsTransfer.handle_event("cancel-import", %{}, loaded)
    assert cancelled.assigns.import_filename == nil

    {:noreply, invalid} =
      preview_import(
        %{
          "data" => %{},
          "filename" => "invalid.json"
        },
        loaded
      )

    assert invalid.assigns.import_filename == nil

    assert :ok = WandererApp.Map.Maintenance.enable(context.map.id)
    {:noreply, imported} = MapContentsTransfer.handle_event("confirm-import", %{}, loaded)
    assert imported.assigns.error == nil
    assert imported.assigns.import_filename == filename

    assert {:ok, finished} =
             MapContentsTransfer.update(%{import_result: {context.map.id, {:ok, %{}}}}, imported)

    assert finished.assigns.import_filename == nil
  end

  defp preview_import(params, socket) do
    {:ok, socket} = MapContentsTransfer.update(%{uploaded_file: params}, socket)
    {:noreply, socket}
  end
end
