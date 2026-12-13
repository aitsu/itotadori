include "format";
include "locale";
include "projects";
def value:
  if .version then .version
  elif .status == "missing_package" then "n/a"
  elif .status == "missing_lock" then $ENV.ITO_LOCKFILE_MISSING
  elif .status == "missing_branch" then $ENV.ITO_BRANCH_MISSING
  elif .status == "no_deployment" then $ENV.ITO_NO_DEPLOYMENT
  else $ENV.ITO_UNKNOWN end;
.filtered as $filtered
| [[$ENV.ITO_PROJECT,$ENV.ITO_PACKAGE,$ENV.ITO_VIEW_KIND,$ENV.ITO_VIEW_NAME,"Branch","Commit",$ENV.ITO_LOCKED_VERSION,$ENV.ITO_LAST_ATTEMPT,
     (if $filtered then $ENV.ITO_CONSTRAINT else empty end),(if $with_info then project_headers else empty end)],
   (.rows[] | [.source,.package,(if .kind == "stage" then "Stage" else "Branch" end),.name,.branch,(.sha // "–"),value,(.last_attempt // "–"),
     (if $filtered then .constraint // "–" else empty end),(if $with_info then .project_info | project_cells else empty end)])]
| if $layout == "csv" then "\uFEFF", (.[] | excel_csv_row, "\r\n") else (aligned_table | ., "\n") end
