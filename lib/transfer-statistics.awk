# Select the SI unit after rounding to avoid displaying 1000 kB at a boundary.
function byte_size(value,    magnitude, divisor, unit, rounded) {
    magnitude = value < 0 ? -value : value
    divisor = 1
    rounded = int(magnitude + 0.5)
    for (unit = 1; rounded >= 1000 && unit < unit_count; unit++) {
        divisor *= 1000
        rounded = int(magnitude * 100 / divisor + 0.5) / 100
    }
    return sprintf("%g %s", value < 0 ? -rounded : rounded, units[unit])
}

BEGIN { unit_count = split("B kB MB GB TB PB EB", units, " ") }

# The timeline is ordered by event timestamp. Only the union of active
# intervals contributes to API wall time, including unfinished attempts.
function advance(t) {
    if (previous && active > 0) api_wall += t - previous
    previous = t
}
$2 == "S" {
    advance($1)
    active++
    if (active > peak) peak = active
    attempted[$4]++
    total++
    retries += $6
    op[$3] = $4 "." $5
    per_op[op[$3]]++
}
$2 == "F" {
    advance($1)
    active--
    if ($5 >= 128) next
    completed++
    if ($5 != 0) network_errors++
    else if ($4 !~ /^2[0-9][0-9]$/) http_errors++
    if ($5 != 0 || $4 !~ /^2[0-9][0-9]$/) bad[$3] = 1
    if ($6 != "-") down += $6
    if ($7 != "-") up += $7
    if ($9) { compressed_responses++; wire += $6; decoded += $10 }
    if ($8 != "-") {
        count++
        seconds += $8
        operation_time[op[$3]] += $8
        if ($8 + 0 > longest + 0) longest = $8
    }
}
$2 == "G" { if (!gql_bad[$3]++) graphql_errors++; bad[$3] = 1 }
$2 == "O" {
    if ($3 == "reuse") reused++
    else if ($3 == "parse" || $3 == "disk_hit" || $3 == "disk_miss") lookups[$3]++
    else if (!seen[$3, $4]++) identities[$3]++
}

END {
    advance(end)
    for (attempt in bad) failed++
    printf "%d %d %d %d %d\n", attempted["rest"], attempted["graphql"], http_errors, network_errors, graphql_errors > (metrics "/counts")
    printf ENVIRON["ITO_COMPRESSION_STATISTICS"], \
        compressed_responses, byte_size(wire), byte_size(decoded), byte_size(decoded - wire)

    if (action == "find" || action == "grep") {
        printf ENVIRON["ITO_FILE_SEARCH_PROJECTS_D_TREE_PAGES_REQUESTED_D"], projects, tree_requests
        if (action == "grep")
            printf ENVIRON["ITO_CONTENT_SEARCH_STATISTICS"], \
                grep_downloads, byte_size(grep_reserved), grep_reused, grep_binary, grep_limited
    } else if (cache == "true") {
        printf ENVIRON["ITO_BLOB_CACHE_HITS_D_FETCHES_D_REUSED_S_UNCOMPRESSED"], \
            cache_hits, cache_downloads, byte_size(cache_bytes)
    } else print ENVIRON["ITO_BLOB_CACHE_OFF"]

    printf ENVIRON["ITO_PAYLOAD_DOWNLOAD_S_UPLOAD_S_TOTAL_S"], byte_size(down), byte_size(up), byte_size(down + up)
    if (projects) printf ENVIRON["ITO_PER_PROJECT_S"], byte_size((down + up) / projects)

    printf ENVIRON["ITO_ELAPSED_TOTAL_3F_S_API_3F_S"], end - start, seconds
    if (count) printf ENVIRON["ITO_PER_REQUEST_3F_S_MAXIMUM_3F_S"], seconds / count, longest
    if (projects) printf ENVIRON["ITO_REQUESTS_PER_PROJECT_2F"], total / projects
    if (total) printf ENVIRON["ITO_MAX_PARALLEL_1"], peak
    if (total != count) printf ENVIRON["ITO_MISSING_MEASUREMENTS_D"], total - count
    printf "\n"
    printf ENVIRON["ITO_REQUEST_OUTCOMES"], total, completed, total - completed, failed, retries
    outside = end - start - api_wall
    printf ENVIRON["ITO_REQUEST_TIME_BREAKDOWN"], api_wall, (outside > 0 ? outside : 0), seconds
    if (profile == "true") {
        if (count) {
            lo = int((count + 1) / 2)
            hi = int((count + 2) / 2)
            p95 = int((95 * count + 99) / 100)
            for (i = 1; (getline value < (metrics "/durations")) > 0; i++) {
                if (i == lo || i == hi) median += value
                if (i == p95) percentile = value
            }
            printf ENVIRON["ITO_REQUEST_PERCENTILES"], (lo == hi ? median : median / 2), percentile
        }
        printf ENVIRON["ITO_REQUEST_OBJECT_METRICS"], identities["object"], identities["lock"], identities["downloaded"], reused
        printf ENVIRON["ITO_PROFILE_REUSED_INVENTORIES"], lookups["parse"]
        disk_lookups = lookups["disk_hit"] + lookups["disk_miss"]
        if (disk_lookups)
            printf ENVIRON["ITO_PROFILE_CACHE_OUTCOMES"], lookups["disk_hit"], lookups["disk_miss"], lookups["disk_hit"] * 100 / disk_lookups
        for (operation in per_op)
            printf ENVIRON["ITO_REQUEST_OPERATION"], operation, per_op[operation], operation_time[operation] > (metrics "/operations")
    }
}
