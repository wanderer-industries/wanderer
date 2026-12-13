defmodule WandererApp.User.UiScaleTest do
  use WandererApp.DataCase, async: true

  alias WandererApp.Api.User

  describe "user ui_scale" do
    test "defaults to 100 on creation" do
      user = insert(:user)
      assert user.ui_scale == 100
    end

    test "updates ui_scale within allowed range 50..200" do
      user = insert(:user)

      assert {:ok, updated} = User.update_ui_scale(user, %{ui_scale: 75})
      assert updated.ui_scale == 75

      assert {:ok, updated_max} = User.update_ui_scale(updated, %{ui_scale: 200})
      assert updated_max.ui_scale == 200

      assert {:ok, updated_min} = User.update_ui_scale(updated_max, %{ui_scale: 50})
      assert updated_min.ui_scale == 50
    end

    test "rejects ui_scale outside allowed range 50..200" do
      user = insert(:user)

      assert {:error, _} = User.update_ui_scale(user, %{ui_scale: 49})
      assert {:error, _} = User.update_ui_scale(user, %{ui_scale: 201})
    end
  end
end
