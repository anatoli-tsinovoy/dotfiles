return {
    profiles = {
        default = {
            leading = {
                "apple-menu",
                "app-menu",
                "workspaces",
                "scratchpads",
            },
            theme = "dotfiles",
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
