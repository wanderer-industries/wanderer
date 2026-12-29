defmodule WandererApp.Map.TransferBatchTest do
  use WandererApp.DataCase, async: false

  alias WandererApp.{Api, Repo, Map.Maintenance, Map.Operations.Transfer}
  alias WandererApp.Map.Operations.Transfer.Batch

  setup do
    user = insert(:user)
    character = insert(:character, %{user_id: user.id})
    map = insert(:map, %{owner_id: character.id})
    on_exit(fn -> Cachex.del(:map_maintenance_cache, map.id) end)
    %{user: user, character: character, map: map}
  end

  test "writes and overwrites large collections in batches without per-record maintenance queries",
       context do
    records = Enum.map(1..1_201, &%{"solar_system_id" => 30_000_000 + &1, "visible" => false})
    seed_catalog(records)

    signatures =
      Enum.map(1..601, &%{"solar_system_id" => 30_000_000 + &1, "eve_id" => "SIG-#{&1}"})

    document = %{"version" => 2, "systems" => records, "signatures" => signatures}
    assert :ok = Maintenance.enable(context.map.id)

    {result, queries} = capture_queries(fn -> import_document(context, document) end)
    assert {:ok, %{systems: 1_201, signatures: 601}} = result
    assert inserts(queries, "map_system_v1") == 3
    assert inserts(queries, "map_system_signatures_v1") == 2
    assert Enum.count(queries, &String.contains?(&1, "pg_advisory_xact_lock(")) == 1
    refute Enum.any?(queries, &String.contains?(&1, "pg_advisory_xact_lock_shared"))
    assert length(queries) < 20

    original =
      Api.MapSystem.read_all_by_map!(%{map_id: context.map.id})
      |> Map.new(&{&1.solar_system_id, &1})

    assert Enum.all?(original, fn {_id, row} ->
             row.visible == false and row.status == 0 and row.locked == false
           end)

    assert Enum.all?(original, fn {_id, row} -> row.inserted_at == row.updated_at end)

    edited =
      document
      |> Map.update!(
        "systems",
        &Enum.map(&1, fn row -> Map.put(row, "description", "Updated") end)
      )
      |> Map.update!(
        "signatures",
        &Enum.map(&1, fn row -> Map.put(row, "description", "Scanned") end)
      )

    {result, queries} =
      capture_queries(fn -> import_document(context, edited, overwrite_existing: true) end)

    assert {:ok, %{systems: 1_201, signatures: 601}} = result
    assert inserts(queries, "map_system_v1") == 3
    assert inserts(queries, "map_system_signatures_v1") == 2
    refute Enum.any?(queries, &String.contains?(&1, "pg_advisory_xact_lock_shared"))

    for row <- Api.MapSystem.read_all_by_map!(%{map_id: context.map.id}) do
      assert row.description == "Updated"
      assert row.id == original[row.solar_system_id].id
      assert row.inserted_at == original[row.solar_system_id].inserted_at
    end

    {result, queries} =
      capture_queries(fn -> import_document(context, edited, overwrite_existing: true) end)

    assert {:ok, %{systems: 0, signatures: 0}} = result
    assert inserts(queries, "map_system_v1") == 0
    assert inserts(queries, "map_system_signatures_v1") == 0
    assert Maintenance.enabled?(context.map.id)
    refute Maintenance.busy?(context.map.id)
  end

  test "a child validation failure rolls back previously written system batches", context do
    records = Enum.map(1..501, &%{"solar_system_id" => 30_000_000 + &1})
    seed_catalog(records)

    document = %{
      "version" => 2,
      "systems" => records,
      "signatures" => [
        %{"solar_system_id" => 30_000_001, "eve_id" => "ABC-123", "deleted" => nil}
      ]
    }

    assert :ok = Maintenance.enable(context.map.id)

    ExUnit.CaptureLog.capture_log(fn ->
      assert {:error, :transfer_failed} = import_document(context, document)
    end)

    assert Api.MapSystem.read_all_by_map!(%{map_id: context.map.id}) == []
    assert Maintenance.enabled?(context.map.id)
    refute Maintenance.busy?(context.map.id)
  end

  test "a source UUID cannot move an existing comment to another parent", context do
    records = [%{"solar_system_id" => 30_000_001}, %{"solar_system_id" => 30_000_002}]
    seed_catalog(records)
    a = insert(:map_system, %{map_id: context.map.id, solar_system_id: 30_000_001})
    b = insert(:map_system, %{map_id: context.map.id, solar_system_id: 30_000_002})

    comment =
      Api.MapSystemComment.create!(%{
        system_id: a.id,
        character_id: context.character.id,
        text: "Original"
      })

    document = %{
      "version" => 2,
      "systems" => records,
      "comments" => [
        %{"solar_system_id" => b.solar_system_id, "source_id" => comment.id, "text" => "Forged"}
      ]
    }

    assert :ok = Maintenance.enable(context.map.id)

    assert {:error, _} =
             import_document(context, document, overwrite_existing: true)

    assert Api.MapSystemComment.by_id!(comment.id).text == "Original"
  end

  test "batch writes cannot bypass maintenance ownership", context do
    batch = Batch.new(Api.MapSystem)

    assert_raise ArgumentError, ~r/maintenance import transaction/, fn ->
      Batch.write(batch, [], context.map.id)
    end

    assert :ok = Maintenance.enable(context.map.id)

    assert_raise ArgumentError, ~r/maintenance import transaction/, fn ->
      Batch.write(batch, [], context.map.id)
    end
  end

  test "signature identity uses the same trimmed value as the resource", context do
    records = [%{"solar_system_id" => 30_000_001}]
    seed_catalog(records)
    assert :ok = Maintenance.enable(context.map.id)

    signature = %{"solar_system_id" => 30_000_001, "eve_id" => "ABC-123", "name" => "First"}
    spaced = Map.merge(signature, %{"eve_id" => " ABC-123 ", "name" => "Updated"})
    document = %{"version" => 2, "systems" => records, "signatures" => [signature, spaced]}
    assert {:ok, %{signatures: 1}} = import_document(context, document)

    document = Map.put(document, "signatures", [spaced, signature])
    assert {:ok, %{signatures: 0}} = import_document(context, document)

    document = Map.put(document, "signatures", [signature, spaced])

    assert {:ok, %{signatures: 1}} =
             import_document(context, document, overwrite_existing: true)

    [system] = Api.MapSystem.read_all_by_map!(%{map_id: context.map.id})

    assert [%{eve_id: "ABC-123", name: "Updated"}] =
             Api.MapSystemSignature.by_system_id!(system.id)

    assert {:ok, %{signatures: 0}} =
             import_document(context, Map.put(document, "signatures", [spaced]),
               overwrite_existing: true
             )
  end

  test "a database error in a later section rolls back all system batches", context do
    records = Enum.map(1..501, &%{"solar_system_id" => 30_000_000 + &1})
    seed_catalog(records)

    document = %{
      "version" => 2,
      "systems" => records,
      "signatures" => [
        %{
          "solar_system_id" => 30_000_001,
          "eve_id" => "ABC-123",
          "description" => "Invalid" <> <<0>>
        }
      ]
    }

    assert :ok = Maintenance.enable(context.map.id)

    ExUnit.CaptureLog.capture_log(fn ->
      assert {:error, :transfer_failed} = import_document(context, document)
    end)

    assert Api.MapSystem.read_all_by_map!(%{map_id: context.map.id}) == []
    assert Maintenance.enabled?(context.map.id)
    refute Maintenance.busy?(context.map.id)
  end

  test "foreign map source IDs are copied with local parents and authors", context do
    source = insert(:map, %{owner_id: context.character.id})
    source_system = insert(:map_system, %{map_id: source.id, solar_system_id: 30_000_001})

    comment =
      Api.MapSystemComment.create!(%{
        system_id: source_system.id,
        character_id: context.character.id,
        text: "Source"
      })

    records = [%{"solar_system_id" => 30_000_001}]
    seed_catalog(records)

    document = %{
      "version" => 2,
      "systems" => records,
      "comments" => [
        %{
          "solar_system_id" => 30_000_001,
          "source_id" => comment.id,
          "text" => "Imported",
          "system_id" => source_system.id,
          "character_id" => Ecto.UUID.generate()
        }
      ]
    }

    assert :ok = Maintenance.enable(context.map.id)
    assert {:ok, %{comments: 1}} = import_document(context, document, overwrite_existing: true)
    [system] = Api.MapSystem.read_all_by_map!(%{map_id: context.map.id})
    assert [copied] = Api.MapSystemComment.by_system_id!(system.id)
    assert copied.id != comment.id
    assert copied.system_id == system.id
    assert copied.character_id == context.character.id
    assert copied.text == "Imported"
    assert Api.MapSystemComment.by_id!(comment.id).text == "Source"
    assert {:ok, %{comments: 0}} = import_document(context, document, overwrite_existing: true)
  end

  test "missing catalog systems reject the import without partial writes", context do
    records = [%{"solar_system_id" => 30_000_001}]
    seed_catalog(records)
    document = %{"version" => 2, "systems" => records ++ [%{"solar_system_id" => 39_999_999}]}
    assert :ok = Maintenance.enable(context.map.id)
    assert {:error, _} = import_document(context, document)
    assert Api.MapSystem.read_all_by_map!(%{map_id: context.map.id}) == []
    refute Maintenance.busy?(context.map.id)
  end

  test "connections, comments and structures cross batch boundaries and remain idempotent",
       context do
    records = Enum.map(1..502, &%{"solar_system_id" => 30_000_000 + &1, "visible" => false})
    seed_catalog(records)

    document = %{
      "version" => 2,
      "systems" => records,
      "connections" => Enum.map(2..502, &%{"source" => 30_000_001, "target" => 30_000_000 + &1}),
      "comments" =>
        Enum.map(
          1..501,
          &%{
            "solar_system_id" => 30_000_001,
            "source_id" => "comment-#{&1}",
            "text" => "Note #{&1}"
          }
        ),
      "structures" =>
        Enum.map(
          1..501,
          &%{
            "solar_system_id" => 30_000_001,
            "source_id" => "structure-#{&1}",
            "structure_type_id" => "35832",
            "structure_type" => "Astrahus",
            "solar_system_name" => "Catalog 30000001",
            "name" => "Citadel #{&1}",
            "end_time" => "2026-12-29T12:00:00.123456Z"
          }
        )
    }

    assert :ok = Maintenance.enable(context.map.id)
    {result, queries} = capture_queries(fn -> import_document(context, document) end)
    assert {:ok, %{systems: 502, connections: 501, comments: 501, structures: 501}} = result

    for resource <- [Api.MapConnection, Api.MapSystemComment, Api.MapSystemStructure] do
      assert inserts(queries, resource.__schema__(:source)) == 2
    end

    system =
      Enum.find(
        Api.MapSystem.read_all_by_map!(%{map_id: context.map.id}),
        &(&1.solar_system_id == 30_000_001)
      )

    comments = Api.MapSystemComment.by_system_id!(system.id)
    structures = Api.MapSystemStructure.by_system_id!(system.id)
    assert length(comments) == 501
    assert Enum.all?(comments, &(&1.character_id == context.character.id))
    assert length(structures) == 501
    assert Enum.all?(structures, &(&1.character_eve_id == context.character.eve_id))
    assert Enum.all?(structures, &(&1.end_time == ~U[2026-12-29 12:00:00.123456Z]))

    assert {:ok, %{systems: 0, connections: 0, comments: 0, structures: 0}} =
             import_document(context, document, overwrite_existing: true)

    edited =
      document
      |> Map.update!(
        "connections",
        &Enum.map(&1, fn row -> Map.put(row, "custom_info", "Updated") end)
      )
      |> Map.update!("comments", &Enum.map(&1, fn row -> Map.put(row, "text", "Updated") end))
      |> Map.update!("structures", &Enum.map(&1, fn row -> Map.put(row, "notes", "Updated") end))

    assert {:ok, %{systems: 0, connections: 501, comments: 501, structures: 501}} =
             import_document(context, edited, overwrite_existing: true)

    assert Enum.all?(
             Api.MapConnection.read_by_map!(%{map_id: context.map.id}),
             &(&1.custom_info == "Updated")
           )

    assert Enum.all?(Api.MapSystemComment.by_system_id!(system.id), &(&1.text == "Updated"))
    assert Enum.all?(Api.MapSystemStructure.by_system_id!(system.id), &(&1.notes == "Updated"))
  end

  test "comments keep the order of the file through import, overwrite and export", context do
    records = [%{"solar_system_id" => 30_000_001}]
    seed_catalog(records)
    texts = Enum.map(1..8, &"Note #{&1}")
    document = %{"version" => 2, "systems" => records, "comments" => comment_records(texts)}

    assert :ok = Maintenance.enable(context.map.id)
    assert {:ok, %{comments: 8}} = import_document(context, document)

    [system] = Api.MapSystem.read_all_by_map!(%{map_id: context.map.id})
    imported = Api.MapSystemComment.by_system_id!(system.id)
    assert newest_first(imported) == Enum.reverse(texts)

    edited_texts = Enum.map(texts, &"#{&1} edited")
    edited = Map.put(document, "comments", comment_records(edited_texts))
    assert {:ok, %{comments: 8}} = import_document(context, edited, overwrite_existing: true)

    overwritten = Api.MapSystemComment.by_system_id!(system.id)
    assert newest_first(overwritten) == Enum.reverse(edited_texts)

    assert Map.new(overwritten, &{&1.id, &1.inserted_at}) ==
             Map.new(imported, &{&1.id, &1.inserted_at})

    assert {:ok, exported} = Transfer.export(context.map.id)
    assert Enum.map(exported["comments"], & &1["text"]) == edited_texts
  end

  defp comment_records(texts) do
    for {text, index} <- Enum.with_index(texts, 1) do
      %{"solar_system_id" => 30_000_001, "source_id" => "comment-#{index}", "text" => text}
    end
  end

  # The comments panel sorts by `updated_at`, which the browser reads in milliseconds.
  defp newest_first(comments) do
    comments
    |> Enum.sort_by(&DateTime.to_unix(&1.updated_at, :millisecond), :desc)
    |> Enum.map(& &1.text)
  end

  defp seed_catalog(records) do
    Repo.insert_all(
      Api.MapSolarSystem,
      Enum.map(records, fn row ->
        %{
          id: Ecto.UUID.generate(),
          solar_system_id: row["solar_system_id"],
          solar_system_name: "Catalog #{row["solar_system_id"]}"
        }
      end),
      on_conflict: :nothing
    )
  end

  defp import_document(context, document, options \\ []),
    do: Transfer.import(context.map.id, document, context.user.id, context.character.id, options)

  defp capture_queries(operation) do
    handler = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler,
      [:wanderer_app, :repo, :query],
      fn _event, _time, metadata, caller ->
        if self() == caller, do: send(caller, {:import_sql, metadata.query})
      end,
      self()
    )

    try do
      result = operation.()
      {result, drain_queries([])}
    after
      :telemetry.detach(handler)
    end
  end

  defp drain_queries(queries) do
    receive do
      {:import_sql, sql} -> drain_queries([sql | queries])
    after
      0 -> queries
    end
  end

  defp inserts(queries, table),
    do: Enum.count(queries, &String.starts_with?(&1, "INSERT INTO \"#{table}\""))
end
