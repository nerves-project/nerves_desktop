defmodule NervesDesktopWeb.HomeLiveTest do
  use NervesDesktopWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  test "renders the device list", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#flash-group")
  end

  test "includes hidden copy notices", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    for id <- ["copy-success", "copy-error"] do
      assert has_element?(view, ~s(##{id}[style="display: none"][data-show][data-hide]))
    end
  end

  test "shows the dev-suffixed version in the sidebar", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/")
    assert html =~ "v#{NervesDesktop.version()}"
    assert html =~ "-dev"
  end

  describe "the MCP server" do
    @describetag capture_log: true

    @device %{
      id: "uart:/dev/home-live-mcp",
      name: "Adapter",
      target: "/dev/home-live-mcp",
      type: :uart
    }

    setup do
      on_exit(fn ->
        NervesDesktop.MCP.disconnect(@device.target)
        NervesDesktop.MCP.stop()
      end)
    end

    test "is started and stopped from the device list", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#start-mcp-server")
      refute has_element?(view, "#mcp-copy")

      view |> element("#start-mcp-server") |> render_click()

      %{url: url} = NervesDesktop.MCP.server()
      assert has_element?(view, "#mcp-server", url)
      assert has_element?(view, "#mcp-copy-url")
      assert has_element?(view, ~s(#mcp-copy-claude_code[title$="nerves-desktop #{url}"]))
      assert has_element?(view, ~s(#mcp-copy-codex[title*="nerves-desktop --url"]))
      refute has_element?(view, "#start-mcp-server")

      view |> element("#stop-mcp-server") |> render_click()

      assert has_element?(view, "#start-mcp-server")
      refute has_element?(view, "#mcp-copy")
    end

    test "is connected to a device from its menu, which starts it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      send(view.pid, {:devices_updated, [@device]})
      refute has_element?(view, ~s([id="mcp-#{@device.id}"]))

      render_click(view, "toggle_menu", %{"id" => @device.id})
      view |> element(~s([id="mcp-toggle-#{@device.id}"]), "Connect MCP server") |> render_click()

      assert has_element?(view, ~s([id="mcp-#{@device.id}"]))
      assert has_element?(view, ~s([id="mcp-log-#{@device.id}"]))
      assert has_element?(view, "#stop-mcp-server")

      render_click(view, "toggle_menu", %{"id" => @device.id})

      view
      |> element(~s([id="mcp-toggle-#{@device.id}"]), "Disconnect MCP server")
      |> render_click()

      refute has_element?(view, ~s([id="mcp-#{@device.id}"]))
      refute has_element?(view, ~s([id="mcp-log-#{@device.id}"]))
      assert has_element?(view, "#stop-mcp-server")

      render_click(view, "toggle_menu", %{"id" => @device.id})
      assert has_element?(view, ~s([id="mcp-last-log-#{@device.id}"]))
    end
  end
end
