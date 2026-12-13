-- Start the FreeBSD services that the shared desktop starts through systemd
-- on Linux. Keep these processes tied to the compositor via its session runner.
hl.on("hyprland.start", function()
    hl.exec_cmd("dbus-update-activation-environment WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XDG_SESSION_DESKTOP HYPRLAND_INSTANCE_SIGNATURE")

    local runner = "~/.config/hypr/scripts/run-session-command --current "
    hl.exec_cmd(runner .. "pipewire")
    hl.exec_cmd(runner .. "wireplumber")
    hl.exec_cmd(runner .. "/usr/local/libexec/hyprpolkitagent")
end)

dofile(os.getenv("XDG_CONFIG_HOME") .. "/hypr/hyprland.lua")
