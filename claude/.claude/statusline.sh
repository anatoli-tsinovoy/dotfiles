#!/usr/bin/env bash
set -euo pipefail

# Keep the literal cwd separate from terminal-safe display text.
{
    IFS= read -r -d '' cwd || exit 1
    IFS= read -r folder || exit 1
    IFS= read -r metrics || exit 1
} < <(jq -jr '
    def clean: gsub("[\u0000-\u001f\u007f-\u009f]"; "?");
    def tokens:
        if . >= 1000000 then "\(. / 100000 | round / 10)M"
        elif . >= 1000 then "\(. / 100 | round / 10)k"
        else tostring end;
    def pad: if . < 10 then "0\(.)" else tostring end;
    def duration:
        (. / 1000 | floor) as $s |
        if $s >= 3600 then "\($s / 3600 | floor)h\($s / 60 | floor % 60 | pad)m"
        else "\($s / 60 | floor)m\($s % 60 | pad)s" end;
    def cost:
        (. * 100 | round) as $c |
        if . > 0 and $c == 0 then "<$0.01"
        else "$\($c / 100 | floor).\($c % 100 | pad)" end;

    (.workspace.current_dir // .cwd // "") as $cwd |
    $cwd, "\u0000",
    (if $cwd == "/" then "/" elif $cwd == env.HOME then "~"
     else $cwd | rtrimstr("/") | split("/") | last // "" | clean end), "\n",
    ([
        ([(.model.display_name // .model.id | strings | "󰚩 \(clean)"),
          (.effort.level | strings | clean)] | join(":") | select(length > 0)),
        (.context_window | [
            (.total_input_tokens | numbers | "↑\(tokens)"),
            (.total_output_tokens | numbers | "↓\(tokens)"),
            (.current_usage | objects |
                (.input_tokens + .cache_creation_input_tokens + .cache_read_input_tokens) |
                numbers | "ctx:\(tokens)"),
            (.used_percentage | numbers | "\(round)%")
        ] | select(length > 0) | " \(join(" "))"),
        (.prompt_cache.hit_ratio | numbers | "󰆼 \(. * 100 | round)%"),
        (.cost.total_cost_usd | numbers | cost),
        (.cost.total_duration_ms | numbers | " \(duration)"),
        (.rate_limits.five_hour.used_percentage | numbers | "5h:\(round)%"),
        (.rate_limits.seven_day.used_percentage | numbers | "7d:\(round)%")
    ] | join("  ")), "\n"
')

if [[ -n $folder ]]; then
    printf '\033[36m %s\033[0m' "$folder"
    if branch=$(git -C "$cwd" symbolic-ref --quiet --short HEAD 2>/dev/null); then
        printf '  \033[35m %s\033[0m' "$branch"
    fi
    [[ -n $metrics ]] && printf '  '
fi
printf '%s\n' "$metrics"
