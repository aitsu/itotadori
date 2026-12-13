include "branches";
include "evidence";
# A branch name and its blob can move between two GraphQL field resolvers.
# Resolve only its commit here. All lockfile lookups below use immutable SHAs.
.errors as $errors
| ($columns[0] | requested_branches) as $refs
| $columns[0][] as $column
| ($column | select_branch($names)) as $branch
| ("head" + ($refs | index($branch) | tostring)) as $alias
| .data.project.repository[$alias].sha as $sha
| {slot:$column.branch, branch:$branch, optional:$column.optional, packages:{},
   sha:null, status:"unknown"}
  + (if any($errors[]?; .path[0:3] == ["project","repository",$alias]) then {}
     elif ($names | index($branch)) == null then {status:"missing_branch"}
     elif ($sha | sha) then {status:"pending", sha:$sha}
     else {} end)
