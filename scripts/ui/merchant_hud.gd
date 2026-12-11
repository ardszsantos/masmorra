extends CanvasLayer
## Wallet counter and touch-safe centered shop panel owned by the merchant service.

signal purchase_requested(offer_id: StringName)

const MENU_FONT = preload("res://assets/fonts/biz-udmincho/BIZUDMincho-Regular.ttf")
const SafeAreaPadding = preload("res://scripts/ui/safe_area_padding.gd")
const COIN_COLOR := Color(1.0, 0.84, 0.35)
const SUCCESS_COLOR := Color(0.55, 1.0, 0.6)
const FAILURE_COLOR := Color(1.0, 0.45, 0.4)
const EFFECT_COLOR := Color(0.8, 0.92, 0.8)
const PANEL_FILL := Color(0.025, 0.025, 0.03, 0.95)
const PANEL_WIDTH := 520.0
const NO_TOUCH := -1

var _wallet: Label
var _panel: PanelContainer
var _balance: Label
var _offer_rows: VBoxContainer
var _message: Label
var _close_button: Button
## Offer id to its row's info label.
var _offer_labels: Dictionary = {}
var _offer_icons: Dictionary = {}
## Offer id to its row's buy button.
var _buy_buttons: Dictionary = {}
## Touches that started on the panel; none of their events reach gameplay.
var _panel_touches: Dictionary = {}
var _touch_index: int = NO_TOUCH
var _pressed_button: Button
var _wallet_tween: Tween


func _ready() -> void:
	layer = 2
	_wallet = _create_label(22, COIN_COLOR)
	# Fits the gap between the status HUD and the minimap in the portrait viewport.
	_wallet.anchor_left = 0.5
	_wallet.anchor_right = 0.5
	_wallet.offset_left = -30.0
	_wallet.offset_right = 112.0
	_wallet.offset_top = 24.0
	_wallet.offset_bottom = 64.0
	_wallet.pivot_offset = Vector2(71.0, 20.0)
	add_child(_wallet)
	# Keeps the coins clear of front cameras, like the rest of the HUD.
	var safe_area := SafeAreaPadding.new()
	add_child(safe_area)
	safe_area.add_control(_wallet)
	_build_panel()
	hide()
	_panel.hide()


func show_wallet(coins: int) -> void:
	_wallet.text = "Moedas: %d" % coins
	_balance.text = _wallet.text
	show()


func pulse_wallet() -> void:
	if _wallet_tween != null:
		_wallet_tween.kill()
	_wallet.scale = Vector2.ONE * 1.25
	_wallet_tween = create_tween()
	_wallet_tween.tween_property(_wallet, "scale", Vector2.ONE, 0.25)


func is_shop_open() -> bool:
	return _panel.visible


func set_shop_open(open: bool) -> void:
	if _panel.visible == open:
		return
	_panel.visible = open
	# Fingers already on the panel stay consumed, but can no longer press anything.
	_touch_index = NO_TOUCH
	_pressed_button = null
	if open:
		_message.text = ""


## Each offer holds id, name, effect, price, icon and blocked, plus either stock
## for a consumable or permanent = true for an item that stays equipped.
func show_offers(offers: Array[Dictionary]) -> void:
	for offer: Dictionary in offers:
		var id: StringName = offer.id
		if not _buy_buttons.has(id):
			_add_offer_row(id)
		var label: Label = _offer_labels[id]
		var icon: TextureRect = _offer_icons[id]
		icon.texture = offer.icon
		var availability := "Item permanente" if offer.get("permanent", false) else "Estoque: %d" % int(offer.stock)
		label.text = "%s\n%s\nPreço: %d moedas · %s" % [offer.name, offer.effect, offer.price, availability]
		var button: Button = _buy_buttons[id]
		var blocked: String = offer.blocked
		button.disabled = not blocked.is_empty()
		button.text = blocked if button.disabled else "Comprar"


func show_message(text: String, success: bool) -> void:
	_message.text = text
	_message.add_theme_color_override("font_color", SUCCESS_COLOR if success else FAILURE_COLOR)


## Handles raw touches so that a second finger can buy while another one moves.
func _input(event: InputEvent) -> void:
	var touch := event as InputEventScreenTouch
	if touch == null:
		var drag := event as InputEventScreenDrag
		if drag != null and _panel_touches.has(drag.index):
			get_viewport().set_input_as_handled()
		return
	if touch.pressed and not touch.canceled:
		if not visible or not _panel.visible or not _is_over(_panel, touch.position):
			return
		_panel_touches[touch.index] = true
		get_viewport().set_input_as_handled()
		if _touch_index == NO_TOUCH:
			_pressed_button = _button_at(touch.position)
			if _pressed_button != null:
				_touch_index = touch.index
	elif _panel_touches.erase(touch.index):
		get_viewport().set_input_as_handled()
		if touch.index != _touch_index:
			return
		var button := _pressed_button
		_touch_index = NO_TOUCH
		_pressed_button = null
		if not touch.canceled and _button_at(touch.position) == button:
			_activate(button)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == Node.NOTIFICATION_PAUSED:
		_panel_touches.clear()
		_touch_index = NO_TOUCH
		_pressed_button = null


func _activate(button: Button) -> void:
	if button == _close_button:
		set_shop_open(false)
		return
	var id: Variant = _buy_buttons.find_key(button)
	if id != null:
		purchase_requested.emit(id as StringName)


## The enabled panel button under a viewport position, or null.
func _button_at(viewport_position: Vector2) -> Button:
	var buttons: Array = _buy_buttons.values()
	buttons.append(_close_button)
	for button: Button in buttons:
		if not button.disabled and _is_over(button, viewport_position):
			return button
	return null


func _is_over(control: Control, viewport_position: Vector2) -> bool:
	var local := control.get_global_transform_with_canvas().affine_inverse() * viewport_position
	return Rect2(Vector2.ZERO, control.size).has_point(local)


func _build_panel() -> void:
	_panel = PanelContainer.new()
	_panel.set_anchors_preset(Control.PRESET_CENTER)
	_panel.offset_left = -PANEL_WIDTH * 0.5
	_panel.offset_right = PANEL_WIDTH * 0.5
	_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	var style := StyleBoxFlat.new()
	style.bg_color = PANEL_FILL
	style.border_color = COIN_COLOR
	style.set_border_width_all(2)
	style.set_corner_radius_all(10)
	style.set_content_margin_all(18.0)
	_panel.add_theme_stylebox_override("panel", style)
	add_child(_panel)
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 12)
	_panel.add_child(rows)
	var title := _create_label(32, Color.WHITE)
	title.text = "Mercante"
	rows.add_child(title)
	_balance = _create_label(22, COIN_COLOR)
	rows.add_child(_balance)
	_offer_rows = VBoxContainer.new()
	_offer_rows.add_theme_constant_override("separation", 12)
	rows.add_child(_offer_rows)
	_message = _create_label(18, SUCCESS_COLOR)
	_message.custom_minimum_size.y = 26.0
	rows.add_child(_message)
	_close_button = _create_button("Fechar")
	rows.add_child(_close_button)


func _add_offer_row(id: StringName) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	_offer_rows.add_child(row)
	var icon := TextureRect.new()
	icon.custom_minimum_size = Vector2(52.0, 52.0)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(icon)
	var label := _create_label(19, EFFECT_COLOR)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(label)
	var button := _create_button("Comprar")
	button.custom_minimum_size.x = 180.0
	button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(button)
	_offer_labels[id] = label
	_offer_icons[id] = icon
	_buy_buttons[id] = button


## Presses are resolved in _input; the button's own signal is deliberately unused.
func _create_button(text: String) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(0.0, 64.0)
	button.focus_mode = Control.FOCUS_NONE
	button.add_theme_font_override("font", MENU_FONT)
	button.add_theme_font_size_override("font_size", 22)
	return button


func _create_label(font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_override("font", MENU_FONT)
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.add_theme_color_override("font_outline_color", Color.BLACK)
	label.add_theme_constant_override("outline_size", 6)
	return label
