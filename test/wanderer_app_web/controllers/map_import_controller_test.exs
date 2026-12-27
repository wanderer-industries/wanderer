defmodule WandererAppWeb.MapImportControllerTest do
  use WandererAppWeb.ConnCase, async: false
  import WandererAppWeb.Factory
  import Phoenix.LiveViewTest

  alias WandererApp.Map.Maintenance
  alias WandererAppWeb.MapImportController
  alias WandererAppWeb.Maps.MapSettings.MapContentsTransfer

  @document %{"version" => 2, "systems" => []}

  setup do
    user = insert(:user)
    character = insert(:character, %{user_id: user.id})
    user = WandererApp.Api.User.by_id!(user.id, load: :characters)
    map = insert(:map, %{owner_id: character.id})
    assert :ok = Maintenance.enable(map.id)
    on_exit(fn -> Cachex.del(:map_maintenance_cache, map.id) end)
    token = MapImportController.upload_token(map.id, user.id, "map-import-test")
    %{user: user, map: map, token: token}
  end

  test "accepts the exact byte limit and delivers the decoded file only on the server", context do
    json = Jason.encode!(@document)
    body = json <> String.duplicate(" ", MapImportController.max_file_bytes() - byte_size(json))
    conn = upload(context, body)
    assert json_response(conn, 200) == %{"ok" => true}

    assert_receive {:phoenix, :send_update, {{MapContentsTransfer, "map-import-test"}, assigns}}
    assert assigns.uploaded_file == %{"data" => @document, "filename" => "test map.json"}
  end

  test "rejects actual body bytes above the limit before attempting JSON decoding", context do
    conn = upload(context, String.duplicate("x", MapImportController.max_file_bytes() + 1))
    assert json_response(conn, 413)["error"] =~ "10 MiB"
    refute_receive {:phoenix, :send_update, _}
  end

  test "accepts a UTF-8 BOM while counting its bytes toward the file limit", context do
    json = <<0xEF, 0xBB, 0xBF>> <> Jason.encode!(@document)
    body = json <> String.duplicate(" ", MapImportController.max_file_bytes() - byte_size(json))
    assert json_response(upload(context, body), 200) == %{"ok" => true}
    assert_receive {:phoenix, :send_update, {{MapContentsTransfer, "map-import-test"}, assigns}}
    assert assigns.uploaded_file["data"] == @document

    assert upload(context, body <> " ").status == 413
    refute_receive {:phoenix, :send_update, _}
  end

  test "malformed JSON inside the limit returns 400", context do
    assert json_response(upload(context, "not JSON"), 400)["error"] =~ "valid JSON"
    refute_receive {:phoenix, :send_update, _}
  end

  test "HTTP upload updates the mounted preview and keeps confirmation available", context do
    {:ok, view, html} =
      live_isolated(build_conn(), __MODULE__.UploadPage,
        session: %{"user_id" => context.user.id, "map_id" => context.map.id}
      )

    [token] =
      html
      |> Floki.parse_document!()
      |> Floki.attribute("[data-upload-token]", "data-upload-token")

    assert upload(context, Jason.encode!(@document), token: token).status == 200
    assert render(view) =~ "test map.json"
    refute has_element?(view, "button[phx-click=confirm-import][disabled]")
  end

  test "the actual HTTP server rejects an oversized chunked body without Content-Length",
       context do
    server = start_supervised!({Bandit, plug: {__MODULE__, context}, ip: {127, 0, 0, 1}, port: 0})
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 5_000)
    on_exit(fn -> :gen_tcp.close(socket) end)

    :ok =
      :gen_tcp.send(socket, [
        "POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n",
        "Content-Type: application/octet-stream\r\nX-Import-Target: ",
        context.token,
        "\r\nConnection: close\r\n\r\n"
      ])

    chunk = String.duplicate("x", 64 * 1024)

    for _ <- 1..div(MapImportController.max_file_bytes(), byte_size(chunk)) do
      :ok = :gen_tcp.send(socket, ["10000\r\n", chunk, "\r\n"])
    end

    :gen_tcp.send(socket, "1\r\nx\r\n0\r\n\r\n")
    assert {:ok, response} = :gen_tcp.recv(socket, 0, 5_000)
    assert response =~ "HTTP/1.1 413"
    refute_receive {:phoenix, :send_update, _}
  end

  test "requires the authenticated map administrator and a matching signed target", context do
    outsider = insert(:user)
    body = Jason.encode!(@document)

    assert upload(context, body, user: nil).status == 403
    assert upload(context, body, user: outsider).status == 403
    assert upload(context, body, token: "forged").status == 403

    token =
      MapImportController.upload_token(Ecto.UUID.generate(), context.user.id, "map-import-test")

    assert upload(context, body, token: token).status == 403
    refute_receive {:phoenix, :send_update, _}
  end

  test "rejects encoded request bodies and requires maintenance", context do
    assert upload(context, Jason.encode!(@document), encoding: "gzip").status == 403
    Cachex.del(:map_maintenance_cache, context.map.id)
    assert upload(context, Jason.encode!(@document)).status == 409
  end

  test "the browser route enforces CSRF", context do
    assert_error_sent 403, fn ->
      context
      |> upload_conn()
      |> put_private(:plug_skip_csrf_protection, false)
      |> post("/maps/#{context.map.slug}/import-file", Jason.encode!(@document))
    end
  end

  defp upload(context, body, opts \\ []) do
    context |> upload_conn(opts) |> post("/maps/#{context.map.slug}/import-file", body)
  end

  defp upload_conn(context, opts \\ []) do
    user = Keyword.get(opts, :user, context.user)

    conn =
      build_conn()
      |> init_test_session(if(user, do: %{user_id: user.id}, else: %{}))
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("x-import-target", Keyword.get(opts, :token, context.token))
      |> put_req_header("x-file-name", URI.encode("test map.json"))

    if opts[:encoding],
      do: put_req_header(conn, "content-encoding", opts[:encoding]),
      else: conn
  end

  # Real Bandit transport for the chunked-body test; route/session/CSRF checks are
  # exercised separately through Endpoint above.
  def init(context), do: context

  def call(conn, context) do
    conn
    |> assign(:current_user, context.user)
    |> MapImportController.create(%{"slug" => context.map.slug})
  end

  defmodule UploadPage do
    use Phoenix.LiveView

    def mount(_params, session, socket) do
      user = WandererApp.Api.User.by_id!(session["user_id"], load: :characters)
      map = WandererApp.Api.Map.by_id!(session["map_id"])
      {:ok, assign(socket, user: user, map: map)}
    end

    def render(assigns) do
      ~H"""
      <.live_component
        module={WandererAppWeb.Maps.MapSettings.MapContentsTransfer}
        id="http-preview-test"
        current_user={@user}
        map_id={@map.id}
        map_slug={@map.slug}
      />
      """
    end
  end
end
