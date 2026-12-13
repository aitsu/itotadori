# Insert values once, even when a value contains a placeholder itself.
def localized($message; $values):
  ($message | split("{}")) as $parts
  | [range($parts | length) as $i | $parts[$i],
      (if $i < ($values | length) then ($values[$i] | tostring) else empty end)] | join("");

def format_stage($stage): $ENV.ITO_STAGE_ALIAS | split("{stage}") | join($stage);
