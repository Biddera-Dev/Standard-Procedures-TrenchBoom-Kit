@tool
extends RefCounted
## Compares how far the police and the bandits have to walk, for map_checker.gd.
##
## In Hostage, TDM and Skirmish the teams start at their own spawnpoints, and setup barriers hold them back
## until the round starts. So the race starts at the barriers: a team can be anywhere behind them by then.
## In VIP there are no barriers and the team spawnpoints aren't used: bandits start at a random phone, police
## at one of the two furthest from it, and any other phone can be the first one to call from
## (gamemode_vip.gd). Phones don't matter in the other modes.
##
## Only walking counts, not dropping down from somewhere.

const Scan := preload("check_floor_scan.gd")

## Less difference than this is a tie.
const TIE := 4.0
## Steps are counted in fifths of a cell: 5 straight, 7 diagonally.
const STRAIGHT := 5
const DIAGONAL := 7
const METRES := Scan.CELL / STRAIGHT
const FAR := 1 << 30

const COLOR_POLICE := Color(0.2, 0.5, 1.0, 0.45)
const COLOR_BANDITS := Color(1.0, 0.25, 0.2, 0.45)
const COLOR_TIE := Color(1.0, 0.85, 0.1, 0.65)

var report: Array[String] = []
var warnings: Array[String] = []
## The colour of every cell both teams can walk to: {cell: color}. Empty if the teams can't be compared.
var colors := {}

## What was found, for tests. Shares of the floor in percent, distances in metres (INF: no way).
var police_first := 0.0
var bandits_first := 0.0
var separated := false
var goals: Array[Dictionary] = []
var vip_police := 0.0
var vip_bandits := 0.0

var _scan: Scan
var _floor: PackedInt32Array
var _index := {}
var _first := PackedInt32Array()
var _next := PackedInt32Array()
var _cost := PackedInt32Array()


## targets: map_checker.gd's list. floor_cells: every cell players can walk to from one of them.
func compare(scan: Scan, floor_cells: PackedInt32Array, targets: Array[Dictionary]) -> void:
	_scan = scan
	_floor = floor_cells
	var police := _cells(targets, "police")
	var bandits := _cells(targets, "bandit")
	var phones: Array[Dictionary] = targets.filter(func(t: Dictionary) -> bool: return t.kind == "phone" and t.cell >= 0)
	if (police.is_empty() or bandits.is_empty()) and phones.size() < 3:
		return
	_link()
	report.append("TEAMS     walking distances; less than %d m apart is a tie" % TIE)
	if police.is_empty() or bandits.is_empty():
		report.append("  Only one team has spawnpoints with standing room, so there is nothing to compare outside VIP.")
	else:
		_compare_spawns(police, bandits, targets)
	if phones.size() >= 3:
		_compare_phones(phones)


static func _cells(targets: Array[Dictionary], kind: String) -> PackedInt32Array:
	var found := PackedInt32Array()
	for target in targets:
		if target.kind == kind and target.cell >= 0:
			found.append(target.cell)
	return found


# ------------------------------------------------------------------ Hostage, TDM, Skirmish

func _compare_spawns(police: PackedInt32Array, bandits: PackedInt32Array, targets: Array[Dictionary]) -> void:
	var from_police := police
	var from_bandits := bandits
	if not _scan.has_barriers():
		report.append("  No setup barriers: the teams can already meet before the round starts. Measured from the spawnpoints.")
	else:
		var police_area := _scan.flood_setup(police)
		var bandit_area := _scan.flood_setup(bandits)
		separated = true
		for cell: int in police_area:
			if bandit_area.has(cell):
				separated = false
				break
		if separated:
			from_police = PackedInt32Array(police_area.keys())
			from_bandits = PackedInt32Array(bandit_area.keys())
			report.append("  Behind their setup barriers the police have %d m2 and the bandits %d m2. Measured from there." % [_area(police_area.size()), _area(bandit_area.size())])
		else:
			report.append("  The setup barriers don't keep the teams apart. Measured from the spawnpoints.")
			warnings.append("The setup barriers don't keep the teams apart: they can walk to each other before the round starts.")

	var a := _distances(from_police)
	var b := _distances(from_bandits)
	var counts := [0, 0, 0]
	var gap := FAR
	for i in _floor.size():
		if a[i] == FAR or b[i] == FAR:
			continue
		gap = mini(gap, a[i] + b[i])
		var winner := _winner(a[i] * METRES, b[i] * METRES)
		counts[winner] += 1
		colors[_floor[i]] = [COLOR_TIE, COLOR_POLICE, COLOR_BANDITS][winner]
	var total: int = counts[0] + counts[1] + counts[2]
	if total == 0:
		report.append("  The teams can't walk to each other (dropping down doesn't count).")
		warnings.append("The police and the bandits can't walk to each other.")
		return
	police_first = 100.0 * counts[1] / total
	bandits_first = 100.0 * counts[2] / total
	report.append("  Police are first on %d%% of the floor, bandits on %d%%, a tie on %d%%. The teams start %d m apart." % [
		roundi(police_first), roundi(bandits_first), roundi(100.0 * counts[0] / total), roundi(gap * METRES)])

	var depots := {}
	for target in targets:
		if target.kind in ["hostage depot", "cash depot"] and target.cell >= 0:
			depots[target.kind] = _distances([target.cell])
	for target in targets:
		if not target.kind in ["hostage", "cash", "hostage depot", "cash depot"] or target.cell < 0:
			continue
		var at: int = _index.get(target.cell, -1)
		if at < 0:
			continue
		var goal := {"title": target.title, "kind": target.kind, "police": _metres(a[at]), "bandits": _metres(b[at]), "depot": INF}
		var line := "  %-14s police %s, bandits %s: %s" % [target.kind, _text(goal.police), _text(goal.bandits),
			["a tie", "police first", "bandits first"][_winner(goal.police, goal.bandits)]]
		if depots.has(target.kind + " depot"):
			goal.depot = _metres(depots[target.kind + " depot"][at])
			line += "; then %s to the drop-off" % _text(goal.depot).strip_edges()
		goals.append(goal)
		report.append("%s   (%s)" % [line, target.title])


## 0: a tie, 1: police, 2: bandits.
static func _winner(police: float, bandits: float) -> int:
	if police == bandits or absf(police - bandits) < TIE:
		return 0
	return 1 if police < bandits else 2


# ------------------------------------------------------------------ VIP

func _compare_phones(phones: Array[Dictionary]) -> void:
	var starts := range(phones.size()).filter(func(i: int) -> bool: return phones[i].start)
	if starts.size() < 2:
		report.append("  VIP: teams need at least 2 phones they can start at ('Use as spawn').")
		return
	var walks: Array[PackedInt32Array] = []
	for phone in phones:
		walks.append(_distances([phone.cell]))
	var share := [0.0, 0.0, 0.0]
	var closest := INF
	var pair := []
	for bandit: int in starts:
		var others := starts.filter(func(i: int) -> bool: return i != bandit)
		var away := func(i: int) -> float: return phones[i].point.distance_squared_to(phones[bandit].point)
		others.sort_custom(func(i: int, j: int) -> bool: return away.call(i) > away.call(j))
		others = others.slice(0, 2)
		for police: int in others:
			var apart := _metres(walks[bandit][_index[phones[police].cell]])
			if apart < closest:
				closest = apart
				pair = [bandit, police]
			var weight := 1.0 / (starts.size() * others.size() * (phones.size() - 2))
			for first in phones.size():
				if first != bandit and first != police:
					var at: int = _index[phones[first].cell]
					share[_winner(_metres(walks[police][at]), _metres(walks[bandit][at]))] += 100.0 * weight
	vip_police = share[1]
	vip_bandits = share[2]
	report.append("  VIP, over all possible starts: the first phone is closer to the bandits in %d%%, to the police in %d%%, a tie in %d%%." % [
		roundi(vip_bandits), roundi(vip_police), roundi(share[0])])
	if pair.size():
		report.append("  VIP teams start at least %s apart (phones at %s and %s)." % [_text(closest).strip_edges(),
			Scan.map_text(phones[pair[0]].point), Scan.map_text(phones[pair[1]].point)])


# ------------------------------------------------------------------ distances

## Lists which cells are next to each other, also diagonally where neither corner is in the way.
func _link() -> void:
	for i in _floor.size():
		_index[_floor[i]] = i
	for cell in _floor:
		_first.append(_next.size())
		var beside := _scan.walk(cell)
		var once := {}
		for other in beside:
			_next.append(_index[other])
			_cost.append(STRAIGHT)
			for corner in _scan.walk(other):
				if corner == cell:
					continue
				if once.has(corner):
					_next.append(_index[corner])
					_cost.append(DIAGONAL)
				once[corner] = true
	_first.append(_next.size())


## How far every cell in the floor list is from the nearest of these, in fifths of a cell.
func _distances(from: PackedInt32Array) -> PackedInt32Array:
	var away := PackedInt32Array()
	away.resize(_floor.size())
	away.fill(FAR)
	# No step is longer than DIAGONAL, so this many lists of cells by distance are enough.
	var waiting: Array[PackedInt32Array] = []
	for i in DIAGONAL + 1:
		waiting.append(PackedInt32Array())
	for cell in from:
		var i: int = _index.get(cell, -1)
		if i >= 0 and away[i] != 0:
			away[i] = 0
			waiting[0].append(i)
	var now := 0
	var empty := 0
	while empty <= DIAGONAL:
		var slot := now % (DIAGONAL + 1)
		var here := waiting[slot]
		waiting[slot] = PackedInt32Array()
		empty = 0 if here.size() else empty + 1
		for i in here:
			if away[i] != now:
				continue  # a shorter way was found since
			for k in range(_first[i], _first[i + 1]):
				var far := now + _cost[k]
				var other := _next[k]
				if far < away[other]:
					away[other] = far
					waiting[far % (DIAGONAL + 1)].append(other)
		now += 1
	return away


static func _metres(steps: int) -> float:
	return INF if steps == FAR else steps * METRES


static func _text(metres: float) -> String:
	return "no way" if metres == INF else "%3d m" % roundi(metres)


static func _area(count: int) -> int:
	return roundi(count * Scan.CELL * Scan.CELL)
