return {
    profiles = {
        default = {
            leading = {
                "workspaces",
                "scratchpads",
            },
            theme = "dotfiles",
            -- OmniWM drops lower-ranked widgets first when the bar fills up.
            priority = {
                "audio-output",
                "input-source",
                "volume",
                "workspaces",
                "clock",
                "control-center",
                "omniwm",
                "hidden-bar",
                "battery-details",
                "wifi",
                "notifications",
                "scratchpads",
                "system-stats",
                "media",
                "active-window",
            },
            trailing = {
                "media",
                "notifications",
                "wifi",
                "control-center",
                "audio-output",
                "volume",
                "input-source",
                "battery-details",
                "clock",
            },
            workspaceBar = {
                -- The bundled profile sets this to zero; let the theme control fill alpha.
                backgroundOpacity = 1.0,
                height = 40,
                position = "overlappingMenuBar",
                systemStatsButton = false,
            },
        },
    },
}
