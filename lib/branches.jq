# Keep the configured columns first so their GraphQL aliases remain stable.
def requested_branches:
  map(.branch) + [.[] | .alternate // empty];

# Only a complete inventory can establish that the primary branch is absent.
def select_branch($names):
  .branch as $primary | .alternate as $alternate
  | if $alternate and ($names | index($primary) == null and index($alternate) != null)
    then $alternate else $primary end;
