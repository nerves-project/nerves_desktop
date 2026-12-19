defmodule NervesDesktopWeb.HomeLiveStaticDevicesTest do
  use NervesDesktopWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias NervesDesktop.StaticDevices

  @host "static-test.example.com"
  @row ~s(#nerves-devices tr)

  setup do
    on_exit(fn ->
      StaticDevices.remove(@host)
      NervesDesktop.DeviceScanner.refresh()
    end)
  end

  defp add(view, host, name \\ "") do
    view |> element("#show-add-device") |> render_click()
    view |> form("#add-device-form", device: %{host: host, name: name}) |> render_submit()
  end

  test "a device added by address is listed until it is removed", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    refute has_element?(view, "#add-device-form")

    add(view, @host, "Bench board")

    refute has_element?(view, "#add-device-form")
    assert has_element?(view, @row, "Bench board")
    assert has_element?(view, @row, @host)
    assert has_element?(view, @row, "Static")
    assert has_element?(view, @row, "Not seen yet")
    refute render(view) =~ "reporting firmware details"

    {:ok, reopened, _html} = live(conn, ~p"/")
    assert has_element?(reopened, @row, "Bench board")

    render_click(view, "toggle_menu", %{"id" => "network:#{@host}"})
    view |> element(~s([id="remove-network:#{@host}"])) |> render_click()

    refute has_element?(view, @row, "Bench board")
  end

  test "a device that is found without being added cannot be removed", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    found = %{
      id: "network:nerves-1234.local",
      name: "nerves-1234",
      hostname: "nerves-1234.local",
      target: "nerves-1234.local",
      type: :network,
      nerves?: true
    }

    send(view.pid, {:devices_updated, [found]})
    render_click(view, "toggle_menu", %{"id" => found.id})

    refute has_element?(view, ~s([id="remove-#{found.id}"]))
    refute has_element?(view, @row, "Static")
  end

  test "an address that cannot be used is explained and kept for fixing", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    add(view, "not a host")

    assert has_element?(view, "#add-device-error", "not a hostname or IP address")
    assert has_element?(view, ~s(#add-device-form input[value="not a host"]))

    view |> element("button", "Cancel") |> render_click()
    refute has_element?(view, "#add-device-form")
  end

  test "adding the same device twice is refused", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    add(view, @host)
    add(view, @host)

    assert has_element?(view, "#add-device-error", "already in the list")
  end
end
