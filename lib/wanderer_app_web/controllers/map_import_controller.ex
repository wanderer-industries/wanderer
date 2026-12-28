defmodule WandererAppWeb.MapImportController do
  use WandererAppWeb, :controller

  alias WandererApp.Map.Maintenance
  alias WandererAppWeb.Maps.MapSettings.MapContentsTransfer

  @max_file_bytes 10 * 1024 * 1024
  @token_salt "map-import-upload"

  def max_file_bytes, do: @max_file_bytes

  def upload_token(map_id, user_id, component_id) do
    Phoenix.Token.sign(WandererAppWeb.Endpoint, @token_salt, %{
      map_id: map_id,
      user_id: user_id,
      pid: self(),
      component_id: component_id
    })
  end

  def create(conn, %{"slug" => slug}) do
    with %{id: user_id} = user <- conn.assigns[:current_user],
         {:ok, map} <- WandererApp.Maps.check_user_can_edit_map(slug, user),
         ["application/octet-stream"] <- get_req_header(conn, "content-type"),
         [] <- get_req_header(conn, "content-encoding"),
         [token] <- get_req_header(conn, "x-import-target"),
         {:ok, %{map_id: map_id, user_id: ^user_id, pid: pid, component_id: component_id}} <-
           Phoenix.Token.verify(WandererAppWeb.Endpoint, @token_salt, token, max_age: 86_400),
         true <- map_id == map.id do
      if Maintenance.enabled?(map.id) and not Maintenance.busy?(map.id) do
        read_file(conn, pid, component_id)
      else
        conn |> put_status(409) |> json(%{error: "Enable Maintenance mode before uploading."})
      end
    else
      _ -> conn |> put_status(403) |> json(%{error: "Map upload is not authorized."})
    end
  end

  defp read_file(conn, pid, component_id) do
    # octet-stream bypasses Plug.Parsers. Bound raw bytes before Jason sees any data;
    # read_body also enforces this for requests using chunked transfer encoding.
    case read_body(conn, length: @max_file_bytes + 1, read_length: 64 * 1024, read_timeout: 5_000) do
      {:ok, body, conn} when byte_size(body) <= @max_file_bytes ->
        case Jason.decode(strip_utf8_bom(body)) do
          {:ok, data} ->
            filename = conn |> get_req_header("x-file-name") |> List.first() || "Map export"

            Phoenix.LiveView.send_update(pid, MapContentsTransfer,
              id: component_id,
              uploaded_file: %{"data" => data, "filename" => URI.decode(filename)}
            )

            json(conn, %{ok: true})

          _ ->
            conn |> put_status(400) |> json(%{error: "Select a valid JSON map export."})
        end

      {status, _body, conn} when status in [:ok, :more] ->
        conn |> put_status(413) |> json(%{error: "Map import file must not exceed 10 MiB."})

      {:error, _reason} ->
        conn |> put_status(400) |> json(%{error: "Could not read the map file."})
    end
  end

  defp strip_utf8_bom(<<0xEF, 0xBB, 0xBF, json::binary>>), do: json
  defp strip_utf8_bom(body), do: body
end
