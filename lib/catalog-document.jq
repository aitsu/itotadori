# jq normally keeps the last duplicate object key. Check every completed value's
# path in the event stream before reconstructing the original catalog document.
[inputs] as $events
| ($events | map(if length == 1 then .[0][:-1] else .[0] end)) as $paths
| if $events == [] or ($paths | length != (unique | length)) then
    # A repeated stage.job field is a common way of trying to enter aliases.
    # Return a distinct status without printing catalog keys or values.
    if $ARGS.named.kind == "builders" and ([$paths[] | select(. == [])] | length) == 1
        and ([$paths[] | select(.[-3] == "stages" and .[-1] == "job")] | length != (unique | length))
    then "" | halt_error(23)
    else error($ENV.ITO_DUPLICATE_KEY_OR_MULTIPLE_DOCUMENTS) end
  else fromstream($events[])
    | if $ARGS.named.kind == "builders" or type == "object" then .
      else error($ENV.ITO_EXPECTED_AN_OBJECT) end
  end
