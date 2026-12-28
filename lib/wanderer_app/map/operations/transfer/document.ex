defmodule WandererApp.Map.Operations.Transfer.Document do
  @moduledoc "Reads the unified map format and migrates v1 and legacy settings files."

  @version 2
  @collections ~w(systems connections signatures comments structures hubs)
  @boolean_options ~w(store_custom_labels show_linked_signature_id show_linked_signature_id_temp_name show_temp_system_name restrict_offline_showing)

  def version, do: @version

  def normalize(%{"version" => version}) when version not in [1, @version],
    do: {:error, {:unsupported_version, version}}

  def normalize(%{"version" => version} = data) when version in [1, @version],
    do: validate(data)

  def normalize(%{"systems" => systems, "connections" => connections} = data)
      when is_list(systems) and is_list(connections),
      do: data |> Map.put("version", @version) |> Map.put("source_format", "legacy") |> validate()

  def normalize(_), do: {:error, :invalid_document}

  defp validate(data) do
    with true <- is_list(data["systems"]),
         true <- Enum.all?(@collections, &is_list(Map.get(data, &1, []))),
         true <- Enum.all?(Map.get(data, "systems", []), &valid_system?/1),
         true <- Enum.all?(Map.get(data, "connections", []), &valid_connection?/1),
         true <- Enum.all?(Map.get(data, "signatures", []), &valid_signature?/1),
         true <- Enum.all?(Map.get(data, "comments", []), &valid_child?/1),
         true <- Enum.all?(Map.get(data, "structures", []), &valid_child?/1),
         true <- Enum.all?(Map.get(data, "hubs", []), &(id(&1) != :error)),
         true <- is_map(Map.get(data, "map_settings", %{})),
         true <- is_map(Map.get(data, "options", %{})),
         true <- valid_options?(get_in(data, ["map_settings", "options"])),
         true <- json_object?(data["default_settings"]) do
      normalized =
        data
        |> Map.put_new("options", %{"include_hubs" => Map.has_key?(data, "hubs")})
        |> then(fn document ->
          Enum.reduce(@collections, document, fn key, acc -> Map.put_new(acc, key, []) end)
        end)
        |> Map.update!(
          "systems",
          &Enum.map(&1, fn system ->
            system
            |> Map.put("solar_system_id", id(system["solar_system_id"] || system["id"]))
            |> Map.put_new("visible", true)
          end)
        )
        |> Map.update!(
          "connections",
          &Enum.map(&1, fn connection ->
            connection
            |> Map.put("source", id(connection["source"]))
            |> Map.put("target", id(connection["target"]))
          end)
        )
        |> Map.update!("hubs", &Enum.map(&1, fn hub -> to_string(id(hub)) end))

      if valid_references?(normalized),
        do: {:ok, normalized},
        else: {:error, :invalid_document}
    else
      _ -> {:error, :invalid_document}
    end
  end

  defp valid_system?(system) when is_map(system) do
    id(system["solar_system_id"] || system["id"]) != :error and
      Map.get(system, "visible", true) in [true, false] and
      valid_position?(system["position"])
  end

  defp valid_system?(_), do: false
  defp valid_position?(nil), do: true
  defp valid_position?(%{"x" => x, "y" => y}), do: is_number(x) and is_number(y)
  defp valid_position?(_), do: false

  defp valid_connection?(connection) when is_map(connection) do
    source = id(connection["source"])
    target = id(connection["target"])

    source != :error and target != :error and source != target
  end

  defp valid_connection?(_), do: false

  defp valid_signature?(signature) when is_map(signature),
    do: valid_child?(signature) and is_binary(signature["eve_id"]) and signature["eve_id"] != ""

  defp valid_signature?(_), do: false
  defp valid_child?(child) when is_map(child), do: id(child["solar_system_id"]) != :error
  defp valid_child?(_), do: false

  defp valid_references?(document) do
    systems = document["systems"]
    ids = MapSet.new(systems, & &1["solar_system_id"])

    MapSet.size(ids) == length(systems) and
      Enum.all?(document["connections"], fn connection ->
        MapSet.member?(ids, connection["source"]) and MapSet.member?(ids, connection["target"])
      end) and
      Enum.all?(~w(signatures comments structures), fn section ->
        Enum.all?(document[section], &MapSet.member?(ids, id(&1["solar_system_id"])))
      end)
  end

  defp valid_options?(nil), do: true

  defp valid_options?(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, options} when is_map(options) ->
        Enum.all?(@boolean_options, &(Map.get(options, &1, "false") in ["true", "false"])) and
          Enum.all?(options, fn {_key, option} -> is_binary(option) end)

      _ ->
        false
    end
  end

  defp valid_options?(_), do: false

  defp json_object?(nil), do: true

  defp json_object?(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, object} when is_map(object) -> true
      _ -> false
    end
  end

  defp json_object?(_), do: false

  def id(value) when is_integer(value) and value > 0, do: value

  def id(value) when is_binary(value) do
    case Integer.parse(value) do
      {parsed, ""} when parsed > 0 -> parsed
      _ -> :error
    end
  end

  def id(_), do: :error
end
