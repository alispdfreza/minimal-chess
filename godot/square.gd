extends ColorRect


var square_pos: Vector2i = Vector2i.ZERO
var main: Node = null


func _ready() -> void:
    # The square receives clicks. Its child Label ignores mouse input.
    mouse_filter = Control.MOUSE_FILTER_STOP


func _gui_input(event: InputEvent) -> void:
    if event is InputEventMouseButton:
        var mouse_event := event as InputEventMouseButton

        if mouse_event.button_index == MOUSE_BUTTON_LEFT and mouse_event.pressed:
            accept_event()

            if is_instance_valid(main):
                main.on_square_clicked(square_pos)