# Pad by character count, including non-ASCII names.
def aligned_table:
  map(@tsv | split("\t"))
  | (transpose | map(map(length) | max)) as $widths
  | .[] | to_entries | map(
      if .key == ($widths | length) - 1 then .value
      else .value + (" " * ($widths[.key] - (.value | length))) end
    ) | join("  ");

# Quote each field individually so embedded semicolons and line breaks stay in one cell.
def excel_csv_row:
  map(if test("\\A\\s*[=+@-]") then "'" + . else . end | [.] | @csv) | join(";");
