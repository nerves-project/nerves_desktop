<!--
  SPDX-FileCopyrightText: None
  SPDX-License-Identifier: CC0-1.0
-->

# Changelog

## Unreleased

* New features
  * Add a device by hostname or IP address when scanning cannot find it. It
    stays in the list, the console and the tray until you remove it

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
