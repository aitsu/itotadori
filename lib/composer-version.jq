# Composer Semver 3.4.4 compatibility. See licenses/composer-semver.txt.
def cv_trim: gsub("^\\s+|\\s+$"; "");
def cv_alias: sub("^(?<source>[^,\\s]+) +as +[^,\\s]+$"; "\(.source)");
def cv_flag: "@(?<flag>stable|RC|beta|alpha|dev)$";
def cv_modifier:
  "[._-]?(?:(?<stage>stable|beta|b|RC|alpha|a|patch|pl|p)(?<serial>(?:[.-]?[0-9]+)*))?(?<dev>[.-]?dev)?";
def cv_expand:
  ascii_downcase | {a:"alpha", b:"beta", p:"patch", pl:"patch", rc:"RC"}[.] // .;
def cv_suffix:
  (if .stage then "-" + (.stage | cv_expand) + (.serial // "" | sub("^[.-]+"; "")) else "" end)
  + (if .dev then "-dev" else "" end);
def cv_pad($value): (. + [$value,$value,$value,$value])[:4];

def cv_normalize:
  cv_trim | cv_alias | sub(cv_flag; ""; "i")
  | if . == "master" or . == "default" or . == "trunk" then "dev-" + . else . end
  | if test("^dev-";"i") then "dev-" + .[4:]
    else
      sub("^(?<base>[^,\\s+]+)\\+\\S+$"; "\(.base)")
      | (capture("^v?(?<digits>[0-9]{1,5}(?:\\.[0-9]+){0,3})" + cv_modifier + "$"; "i") // null) as $classic
      | (if $classic then $classic | .digits |= (split(".") | cv_pad("0") | join("."))
         else capture("^v?(?<digits>[0-9]{4}(?:[.:-]?[0-9]{2}){1,6}(?:[.:-]?[0-9]{1,3}){0,2})" + cv_modifier + "$"; "i")
           | .digits |= gsub("[.:-]"; ".") end // null) as $tag
      | if $tag then $tag | .digits + (if .stage == "stable" then "" else cv_suffix end)
        else (capture("^v?(?<digits>[0-9]+(?:\\.(?:[0-9]+|[x*])){0,3})[.-]?dev$";"i").digits
          | split(".") | cv_pad("x") | map(if test("^[x*]$";"i") then "9999999" else . end)
          | join(".") + "-dev") // error("invalid locked version")
        end
    end;

# On 64-bit Ubuntu and macOS, PHP reads each numeric part as a signed long.
def cv_number_key:
  sub("^0+";"") | "9223372036854775807" as $max
  | if length > 19 or (length == 19 and . > $max) then $max else . end
  | [4,length,.];

# The end marker ranks above pre-releases and below an additional number or patch.
def cv_key:
  if startswith("dev-") then .
  else [scan("[0-9]+|[A-Za-z]+") |
    if test("^[0-9]") then cv_number_key
    else [({dev:0,alpha:1,beta:2,RC:3,rc:3,patch:5}[.] // -1)] end] + [[4]] end;

def cv_bound($op; $normalized): {op:$op, key:($normalized | cv_key)};

def cv_range_parts:
  capture("^v?(?<digits>[0-9]+(?:\\.[0-9]+){0,3})(?:" + cv_modifier
    + "|(?<branch>\\.[x*][.-]?dev))(?:\\+\\S+)?$";"i")
  | .digits |= split(".");

def cv_increment:
  # jq 1.6 numbers lose adjacent integers above 2^53. Carry directly on digits.
  sub("^0+";"") | capture("^(?<prefix>.*?)(?<nines>9*)$")
  | (if (.prefix | length) == 0 then "1" else .prefix[:-1] + (.prefix[-1:] | tonumber + 1 | tostring) end)
    + ("0" * (.nines|length));

def cv_next($digits; $index):
  ($digits[:$index] + [($digits[$index] | cv_increment)])
  | cv_pad("0") | join(".") + "-dev";

def cv_range:  # caret or tilde
  .[:1] as $operator | .[1:] as $raw
  | ($raw | cv_range_parts // error("invalid range")) as $parts
  | $parts.digits as $digits
  | (if $operator == "~" then [0, (($digits|length) + (if $parts.branch then 1 else 0 end) - 2)] | max
     elif $digits[0] != "0" or ($digits|length) == 1 then 0
     elif $digits[1] != "0" or ($digits|length) == 2 then 1 else 2 end) as $index
  | cv_bound(">="; ($raw + (if $parts.stage or $parts.dev or $parts.branch then "" else "-dev" end) | cv_normalize)),
    cv_bound("<"; cv_next($digits; $index));

def cv_hyphen:
  ([splits(" +- +")] | select(length == 2)) // error("invalid hyphen range") | . as $ends
  | ($ends | map(cv_range_parts) | select(length == 2)) // error("invalid hyphen range")
  | . as [$low,$high]
  | cv_bound(">="; ($ends[0] | cv_normalize) + (if $low.stage or $low.dev or $low.branch then "" else "-dev" end)),
    (if ($high.digits|length) >= 3 or $high.stage or $high.dev or $high.branch
     then cv_bound("<="; ($ends[1] | cv_normalize))
     else ($ends[1] | cv_normalize) as $validated | cv_bound("<"; cv_next($high.digits; ($high.digits|length)-1)) end);

def cv_compare_term($flag):
  capture("^(?<op><>|!=|>=?|<=?|==?)?\\s*(?<raw>.+)$")
  | (.op // "=") as $op | .raw as $raw
  | (try ($raw | cv_normalize) catch
      (if $raw | test("^[0-9a-zA-Z./-]+-dev$") then "dev-" + $raw[:-4] else error("invalid comparator") end)) as $v
  | (if ($op != "=" and $op != "==" and $flag and $flag != "stable") and
          ($v | test("^dev-|-dev$|-(alpha|beta|RC)";"i") | not) then $v + "-" + $flag
     elif ($op == "<" or $op == ">=") and ($raw | startswith("dev-") or test("-" + cv_modifier + "$";"i") | not)
       then $v + "-dev"
     else $v end) as $limit
  | cv_bound((if $op == "==" then "=" elif $op == "<>" then "!=" else $op end); $limit);

def cv_term:
  cv_alias
  | (capture("^(?<base>[^,\\s]*?)" + cv_flag; "i") // null) as $flagged
  | if $flagged then $flagged.base | if . == "" then "*" else . end else . end
  | sub("^(?<branch>dev-[^,\\s@]+?|[^,\\s@]+?\\.x-dev)#.+$"; "\(.branch)"; "i")
  | if test("^[x*]$";"i") then empty
    elif test("^v?[x*](?:\\.[x*])*$";"i") then cv_bound(">=";"0.0.0.0-dev")
    elif startswith("^") or startswith("~") then cv_range
    elif test(" +- +") then cv_hyphen
    elif test("^v?[0-9]+(?:\\.[0-9]+){0,2}(?:\\.[xX*])+$") then
      sub("^v";"") | split(".") | map(select(test("^[0-9]+$"))) as $digits
      | ($digits | cv_pad("0") | join(".") + "-dev") as $low
      | (if $low == "0.0.0.0-dev" then empty else cv_bound(">=";$low) end),
        cv_bound("<";cv_next($digits; ($digits|length)-1))
    else cv_compare_term($flagged.flag) end;

# An OR of AND groups, compiled before any lockfile or API access.
def cv_compile:
  if test("[\\x00-\\x08\\x0a-\\x1f\\x7f]") then error("invalid control character") else . end
  | cv_trim | [splits("\\s*\\|\\|?\\s*") |
    if . == "" then error("empty alternative") else . end
    | [splits("(?<=.)(?<!as)(?<![=>< ,]) *(?<!-)[, ](?!-) *(?!,|as|$)") | cv_term]];

def cv_test($term):
  $term.key as $limit
  | if $term.op == "=" then . == $limit
    elif $term.op == "!=" then . != $limit
    elif type == "string" or ($limit|type) == "string" then false
    elif $term.op == ">" then . > $limit elif $term.op == ">=" then . >= $limit
    elif $term.op == "<" then . < $limit else . <= $limit end;

def cv_satisfies($groups):
  cv_normalize | cv_key as $version | any($groups[]; all(.[]; . as $term | $version | cv_test($term)));
