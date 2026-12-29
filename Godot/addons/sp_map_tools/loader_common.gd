@tool
extends RefCounted
## Copied from the Custom Map Loader's common.gd, so the map.json preview reads values as the game does.
## Change them there first.

const LOG := "[SP Map Tools]"


## Text from map.json, other players or the host, made safe to show: control characters are
## removed (newlines and tabs become spaces when single_line is true), and the result is capped
## at max_length characters.
static func clean_text(value: Variant, max_length: int, single_line: bool = false) -> String:
	if value == null or max_length <= 0:
		return ""
	var text := str(value)
	var out := PackedStringArray()
	var last_was_space := false
	for i in text.length():
		var code := text.unicode_at(i)
		if code == 13:
			continue
		if code < 32 or code == 127:
			if code == 10:
				if single_line:
					if out.size() > 0 and not last_was_space:
						out.append(" ")
						last_was_space = true
				else:
					out.append("\n")
					last_was_space = false
			elif code == 9 or single_line:
				if out.size() > 0 and not last_was_space:
					out.append(" ")
					last_was_space = true
			continue
		var part := text.substr(i, 1)
		if single_line and code == 32:
			if last_was_space:
				continue
			last_was_space = true
		else:
			last_was_space = false
		out.append(part)
		if out.size() >= max_length:
			break
	return "".join(out).strip_edges().left(max_length)


static func clamped_number(value: Variant, fallback: float, limits: Array) -> float:
	return clampf(number(value, fallback), float(limits[0]), float(limits[1]))


## A colour from a map or map.json: "#rrggbb", "r g b" (0-255 or 0-1), [r, g, b] or "Color(r, g, b, 1)"
## as in the game's .tres files.
static func color(value: Variant, fallback: Color) -> Color:
	var text := str(value).strip_edges()
	if text.is_valid_html_color():
		return Color.html(text)
	var parts := number_list(value)
	if parts.size() < 3:
		return fallback
	for i in 3:
		if not is_finite(parts[i]):
			return fallback
	var scale := 255.0 if (parts[0] > 1.0 or parts[1] > 1.0 or parts[2] > 1.0) else 1.0
	return Color(
		clampf(parts[0] / scale, 0.0, 1.0),
		clampf(parts[1] / scale, 0.0, 1.0),
		clampf(parts[2] / scale, 0.0, 1.0))


static func to_bool(value: Variant, fallback: bool) -> bool:
	if value is bool:
		return value
	if value is int or value is float:
		return float(value) != 0.0
	if value is String:
		var text: String = value.strip_edges().to_lower()
		if text in ["true", "1", "yes", "on"]:
			return true
		if text in ["false", "0", "no", "off"]:
			return false
	return fallback


## The numbers in "1 2", [1, 2] or "Vector2(1, 2)"; empty if anything in it isn't a number.
static func number_list(value: Variant) -> PackedFloat64Array:
	var text := str(value)
	text = text.substr(text.find("(") + 1)
	for mark in ["[", "]", ")", ","]:
		text = text.replace(mark, " ")
	var numbers := PackedFloat64Array()
	for part in text.split(" ", false):
		if not part.is_valid_float():
			return PackedFloat64Array()
		numbers.append(part.to_float())
	return numbers


static func number(value: Variant, fallback: float) -> float:
	var text := str(value).strip_edges()
	if not (text.is_valid_float() or text.is_valid_int()):
		return fallback
	var result := text.to_float()
	return result if is_finite(result) else fallback
