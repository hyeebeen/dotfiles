-- Ergonomic macOS shortcuts that avoid default macOS / Rex system bindings
-- (e.g. avoids Option+Cmd+W "Close All Windows").
-- Every action is also searchable via Command Palette (Cmd+Shift+P).

rex.bind("alt+cmd+p", "open_project")
rex.bind("alt+cmd+a", "spawn_agent")
rex.bind("alt+cmd+g", "open_worktree")
rex.bind("alt+cmd+o", "open_port")
rex.bind("alt+cmd+l", "label_from_cwd")

-- Host switcher (Option+Cmd+H is macOS "Hide Others", so bind Ctrl+Cmd+H and Option+Cmd+S).
rex.bind("ctrl+cmd+h", "client.host.switch")
rex.bind("alt+cmd+s", "client.host.switch")
