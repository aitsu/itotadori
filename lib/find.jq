# Quote regex syntax before adding the two filename wildcards.
def regex_char:
  . as $c | if "\\.^$|()[]{}+?*" | contains($c) then "\\" + $c else $c end;

def find_filters($names; $directory; $ignore):
  ($names | split(",") | map(gsub("^\\s+|\\s+$"; ""))) as $patterns
  | if ($patterns | length == 0 or any(.[]; length == 0 or contains("/") or test("[[:cntrl:]]")))
    then error("invalid name pattern") else . end
  | {name: ("\\A(?:" + ($patterns | unique | map(
        gsub("\\*+"; "*") | split("") | map(
          if . == "*" then ".*" elif . == "?" then "." else regex_char end) | join("")
      ) | join("|")) + ")\\z"),
     directory: ("\\A" + ($directory | split("") | map(regex_char) | join(""))
       + (if $directory == "" then "" else "/" end)),
     flags: (if $ignore then "im" else "m" end)};

def rest_page($missing_dir):
  if type == "array" and all(.[];
    (.path | type == "string" and length > 0) and
    (.type == "tree" or .type == "blob" or .type == "commit" or .type == "submodule"))
  then {count:length, first:.[0].path} +
    (if $missing_dir == "" then {files:[.[] | select(.type == "blob") | .path]}
     else {files:[], listed:any(.[]; .type == "tree" and .path == $missing_dir)} end)
  else error("invalid REST tree") end;

def graphql_page:
  .data.project.repository.paginatedTree
  | if (.nodes | type != "array") or (.pageInfo.hasNextPage | type != "boolean")
      or (.pageInfo.hasNextPage and (.pageInfo.endCursor | type != "string" or length == 0 or test("[[:cntrl:]]")))
      or any(.nodes[]; (.blobs.nodes | type != "array") or .blobs.pageInfo.hasNextPage != false
           or any(.blobs.nodes[]; .path | type != "string" or length == 0))
    then error("incomplete GraphQL tree") else . end
  | {next:(if .pageInfo.hasNextPage then .pageInfo.endCursor else "" end),
     files:[.nodes[].blobs.nodes[].path]};

def find_page($protocol; $filters; $missing_dir):
  (if $protocol == "rest" then rest_page($missing_dir) else graphql_page end)
  | .files |= map(select(test($filters.directory; $filters.flags) and
                         (split("/")[-1] | test($filters.name; $filters.flags))));
