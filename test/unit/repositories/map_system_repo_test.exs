defmodule WandererApp.MapSystemRepoTest do
  use ExUnit.Case, async: true

  alias WandererApp.MapSystemRepo

  describe "get_filtered_labels/2" do
    test "preserves drifters and driftersUpdatedAt when store_custom_labels is false" do
      raw =
        Jason.encode!(%{
          "customLabel" => "HOME",
          "labels" => ["a", "1"],
          "drifters" => "multiple",
          "driftersUpdatedAt" => "2026-12-13T21:58:05.000Z"
        })

      result =
        raw
        |> MapSystemRepo.get_filtered_labels(false)
        |> Jason.decode!()

      assert result == %{
               "labels" => [],
               "drifters" => "multiple",
               "driftersUpdatedAt" => "2026-12-13T21:58:05.000Z"
             }
    end

    test "preserves both customLabel and drifters when store_custom_labels is true" do
      raw =
        Jason.encode!(%{
          "customLabel" => "HOME",
          "labels" => ["a"],
          "drifters" => "single",
          "driftersUpdatedAt" => "2026-12-13T21:58:05.000Z"
        })

      result =
        raw
        |> MapSystemRepo.get_filtered_labels(true)
        |> Jason.decode!()

      assert result == %{
               "customLabel" => "HOME",
               "labels" => [],
               "drifters" => "single",
               "driftersUpdatedAt" => "2026-12-13T21:58:05.000Z"
             }
    end

    test "returns nil when neither customLabel (if stored) nor drifters is present" do
      raw = Jason.encode!(%{"customLabel" => "HOME", "labels" => ["a"]})
      assert MapSystemRepo.get_filtered_labels(raw, false) == nil
      assert MapSystemRepo.get_filtered_labels(nil, true) == nil
      assert MapSystemRepo.get_filtered_labels("a,b", true) == nil
    end
  end
end
