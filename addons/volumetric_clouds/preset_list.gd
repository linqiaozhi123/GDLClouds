@tool
extends RefCounted
## The picker and the demo share a short list without renumbering saved presets.

const BANK_SIZE := 9
const BANK_NAMES := ["基础云型", "组合天空", "实景天空"]
const SELECTED := 3
const FEATURED := [9, 3, 11, 13, 14, 15, 7, 17, 20]


static func page_for(index: int, featured: bool) -> int:
	if featured and (index < 0 or index in FEATURED):
		return SELECTED
	return floori(float(index) / BANK_SIZE) if index >= 0 else 1


static func preset_at(bank: int, slot: int) -> int:
	return FEATURED[slot] if bank == SELECTED else bank * BANK_SIZE + slot
