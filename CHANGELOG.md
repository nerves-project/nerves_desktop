<!--
  SPDX-FileCopyrightText: None
  SPDX-License-Identifier: CC0-1.0
-->

# Changelog

## Unreleased

* Breaking changes
  * One MCP server now serves every device, where each device had its own. Add
    it to your agent again from the Devices page. Its tools take the device to
    work on, which is the hostname, address or serial port of a device in the
    list. Devices that had a server are connected to the new one

* New features
  * The MCP server offers every Nerves, serial and added device in the list.
    Connect a device from its menu, or let the agent connect the ones it uses
  * Add a device by hostname or IP address when scanning cannot find it. It
    stays at the top of the list, with the time you added it, and in the console
    and the tray, until you remove it
  * The tray menu shows whether each device connected to the MCP server is up
    or down
  * The device list takes less width, so it fits a small laptop screen
  * The sidebar reaches the top of the window on macOS

## v0.2.0

* New features
  * Run an MCP server for each device, so agents can run code on it and read its
    logs. Copy the URL or a setup command for Claude Code or Codex
  * Add a tray icon with a menu for your devices and their MCP servers. Closing
    the window now keeps the app running in the tray
  * Show when each device was found, with new devices first and highlighted

* Changes
  * Hide unknown network devices behind a toggle
  * Confirm when something is copied to the clipboard
  * Show more on the resources page at once
  * Update to Elixir 1.20, OTP 29 and Tauri 2.13

## v0.1.1

* Changes
  * Fix device discovery on macOS

## v0.1.0

Initial release
