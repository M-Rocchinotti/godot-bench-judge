@tool
extends RefCounted
## Frame-time CSV in the generic format: one header line, one row per frame,
## the first column is "ms" (frame time in milliseconds), any further columns
## are extra numbers (draw calls, objects, ...). Comma separated, "." as the
## decimal point, no quoting.
##
##     ms,frame,t_s,draw_calls
##     16.712,1201,0.017,842
##
## Data is column-major: a Dictionary of column name -> PackedFloat64Array
## (or PackedInt64Array for whole numbers).


## Builds the CSV text. Returns "" and pushes an error if the columns are
## invalid. Columns shorter than the first one end the table early.
static func to_text(columns: PackedStringArray, data: Dictionary, decimals: int = 3) -> String:
	var problem: String = check_columns(columns, data)
	if not problem.is_empty():
		push_error("bench_judge CSV: " + problem)
		return ""
	var rows: int = -1
	for col in columns:
		var size: int = data[col].size()
		rows = size if rows < 0 else mini(rows, size)
	var fmt: String = "%." + str(clampi(decimals, 0, 9)) + "f"
	var lines := PackedStringArray()
	lines.append(",".join(columns))
	var cells := PackedStringArray()
	cells.resize(columns.size())
	for r in range(rows):
		for c in range(columns.size()):
			var column: Variant = data[columns[c]]
			if typeof(column) == TYPE_PACKED_INT64_ARRAY or typeof(column) == TYPE_PACKED_INT32_ARRAY:
				cells[c] = str(column[r])
			else:
				cells[c] = fmt % float(column[r])
		lines.append(",".join(cells))
	return "\n".join(lines) + "\n"


## Returns "" when the columns can be written, else the problem.
static func check_columns(columns: PackedStringArray, data: Dictionary) -> String:
	if columns.is_empty():
		return "no columns"
	if columns[0] != "ms":
		return "the first column must be 'ms', got '%s'" % columns[0]
	var seen := {}
	for col in columns:
		if col.is_empty() or col.contains(",") or col.contains("\"") or col.contains("\n") or col.contains("\r"):
			return "invalid column name '%s'" % col.c_escape()
		if seen.has(col):
			return "duplicate column '%s'" % col
		seen[col] = true
		if not data.has(col):
			return "no data for column '%s'" % col
		var kind: int = typeof(data[col])
		if kind != TYPE_PACKED_FLOAT64_ARRAY and kind != TYPE_PACKED_FLOAT32_ARRAY and kind != TYPE_PACKED_INT64_ARRAY and kind != TYPE_PACKED_INT32_ARRAY:
			return "column '%s' must be a packed number array" % col
	return ""


static func write_file(path: String, columns: PackedStringArray, data: Dictionary, decimals: int = 3) -> Error:
	var text: String = to_text(columns, data, decimals)
	if text.is_empty():
		return ERR_INVALID_DATA
	var dir_err: Error = DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if dir_err != OK and not DirAccess.dir_exists_absolute(path.get_base_dir()):
		return dir_err
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(text)
	file.close()
	return OK


## Parses CSV text. Returns {"columns": PackedStringArray,
## "data": {name: PackedFloat64Array}, "rows": int, "error": String}.
## "error" is "" on success. Blank lines are ignored; "\r\n" is accepted.
static func parse_text(text: String) -> Dictionary:
	var result := {"columns": PackedStringArray(), "data": {}, "rows": 0, "error": ""}
	var lines: PackedStringArray = text.replace("\r\n", "\n").replace("\r", "\n").split("\n", false)
	if lines.is_empty():
		result["error"] = "empty CSV"
		return result
	var columns: PackedStringArray = lines[0].strip_edges().split(",")
	for i in range(columns.size()):
		columns[i] = columns[i].strip_edges()
	# Read row-major into one flat array first: a packed array stored inside
	# an Array is copied on write, so appending to it in place would be lost.
	var flat := PackedFloat64Array()
	var width: int = columns.size()
	var rows: int = 0
	for n in range(1, lines.size()):
		var line: String = lines[n].strip_edges()
		if line.is_empty():
			continue
		var cells: PackedStringArray = line.split(",")
		if cells.size() != width:
			result["error"] = "line %d has %d cells, expected %d" % [n + 1, cells.size(), width]
			return result
		for c in range(width):
			var cell: String = cells[c].strip_edges()
			if not cell.is_valid_float():
				result["error"] = "line %d, column '%s': '%s' is not a number" % [n + 1, columns[c], cell]
				return result
			flat.append(cell.to_float())
		rows += 1
	var data := {}
	for c in range(width):
		var column := PackedFloat64Array()
		column.resize(rows)
		for r in range(rows):
			column[r] = flat[r * width + c]
		data[columns[c]] = column
	result["columns"] = columns
	result["data"] = data
	result["rows"] = rows
	return result


static func read_file(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"columns": PackedStringArray(), "data": {}, "rows": 0, "error": "file not found: %s" % path}
	return parse_text(FileAccess.get_file_as_string(path))
