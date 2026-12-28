extends Control


const BRIDGE_IP := "127.0.0.1"
const BRIDGE_PORT := 7070

const FILES := "abcdefgh"
const INVALID_SQUARE := Vector2i(-1, -1)

const LIGHT_COLOR := Color("EBECD0")
const DARK_COLOR := Color("739552")
const SELECTED_COLOR := Color("F5F682")

const ENGINE_TIMEOUT := 3.0

const PIECE_TEXTURES := {
    "P": "res://assets/pieces/whitePawn.png",
    "N": "res://assets/pieces/whiteKnight.png",
    "B": "res://assets/pieces/whiteBishop.png",
    "R": "res://assets/pieces/whiteRook.png",
    "Q": "res://assets/pieces/whiteQueen.png",
    "K": "res://assets/pieces/whiteKing.png",
    "p": "res://assets/pieces/blackPawn.png",
    "n": "res://assets/pieces/blackKnight.png",
    "b": "res://assets/pieces/blackBishop.png",
    "r": "res://assets/pieces/blackRook.png",
    "q": "res://assets/pieces/blackQueen.png",
    "k": "res://assets/pieces/blackKing.png"
}


var udp := PacketPeerUDP.new()
var piece_textures: Dictionary = {}

var move_history: Array[String] = []
var board_state: Dictionary = {}

var selected_square: Vector2i = INVALID_SQUARE

var waiting_for_engine := false
var waiting_for_perft := false
var game_over := false

var legal_moves: Dictionary = {}

var previous_board: Dictionary = {}
var previous_history: Array[String] = []
var engine_timeout_timer := 0.0

var dot_style: StyleBoxFlat
var ring_style: StyleBoxFlat
var result_label: Label
var active_fen := ""
var promotion_popup: PopupMenu
var pending_promotion_move := ""
var opening_black_move := ""

@onready var board_grid: GridContainer = $Board


func _make_dot_style() -> StyleBoxFlat:
    var style := StyleBoxFlat.new()
    style.bg_color = Color(0.0, 0.0, 0.0, 0.30)
    style.set_corner_radius_all(999)
    return style


func _make_ring_style() -> StyleBoxFlat:
    var style := StyleBoxFlat.new()
    style.bg_color = Color(0.0, 0.0, 0.0, 0.0)
    style.border_color = Color(0.0, 0.0, 0.0, 0.30)
    style.set_border_width_all(5)
    style.set_corner_radius_all(999)
    return style


func _get_legal_destinations(from_pos: Vector2i) -> Dictionary:
    var from_uci: String = _position_to_uci(from_pos)
    var result := {}

    for raw_move in legal_moves.keys():
        var move: String = str(raw_move)

        if move.substr(0, 2) != from_uci:
            continue

        var dest: String = move.substr(2, 2)
        var dest_pos: Vector2i = _uci_to_position(dest)

        if dest_pos != INVALID_SQUARE:
            result[dest_pos] = true

    return result


func _ready() -> void:
    var bind_error := udp.bind(0, "127.0.0.1")
    if bind_error != OK:
        push_error("[gui] Could not bind UDP socket: " + str(bind_error))
        set_process(false)
        return

    var destination_error := udp.set_dest_address(BRIDGE_IP, BRIDGE_PORT)
    if destination_error != OK:
        push_error("[gui] Could not set bridge destination: " + str(destination_error))
        udp.close()
        set_process(false)
        return

    for key in PIECE_TEXTURES:
        var path: String = PIECE_TEXTURES[key]
        var tex := load(path)
        if tex == null:
            push_error("[gui] Missing piece texture: " + path)
        piece_textures[key] = tex

    dot_style = _make_dot_style()
    ring_style = _make_ring_style()

    _initialize_board()
    _configure_squares()
    _create_result_label()
    _create_test_controls()
    _create_promotion_popup()
    render_board()

    print("[gui] UDP socket bound. Sending commands to the bridge.")
    _send_command("uci")
    _send_command("isready")


func _exit_tree() -> void:
    if udp.is_bound():
        _send_command("quit")
        udp.close()


func _process(delta: float) -> void:
    if waiting_for_engine:
        engine_timeout_timer += delta
        if engine_timeout_timer > ENGINE_TIMEOUT:
            engine_timeout_timer = 0.0
            waiting_for_engine = false
            board_state = previous_board.duplicate(true)
            move_history = previous_history.duplicate()
            selected_square = INVALID_SQUARE
            render_board()
            print("[gui] Engine timeout. Move rolled back. Check the bridge/Stockfish.")
    else:
        engine_timeout_timer = 0.0

    while udp.get_available_packet_count() > 0:
        var packet: PackedByteArray = udp.get_packet()
        var text := packet.get_string_from_utf8()

        for raw_line in text.split("\n", false):
            var line := raw_line.strip_edges()
            if line.is_empty():
                continue
            print("[gui <- bridge] ", line)
            _handle_engine_line(line)


func _handle_engine_line(line: String) -> void:
    if line.begins_with("bestmove"):
        _handle_bestmove(line)
        return

    if line.begins_with("Nodes searched:"):
        waiting_for_perft = false
        var total: int = line.substr("Nodes searched:".length()).strip_edges().to_int()
        print("[gui] Legal moves loaded: ", legal_moves.size(), " (nodes ", total, ")")

        if total == 0:
            _finish_game_with_no_player_moves()
        elif not opening_black_move.is_empty() and move_history.is_empty():
            _start_black_test_move()
        return

    if line == "readyok":
        _request_legal_moves()
        return

    if _is_perft_move_line(line):
        var move := line.substr(0, line.find(":"))
        legal_moves[move] = true


func _is_perft_move_line(line: String) -> bool:
    var colon := line.find(":")
    if colon < 4 or colon > 5:
        return false

    var move := line.substr(0, colon)
    if move.length() < 4 or move.length() > 5:
        return false

    if FILES.find(move[0]) == -1 or FILES.find(move[2]) == -1:
        return false

    if move[1] < "1" or move[1] > "8" or move[3] < "1" or move[3] > "8":
        return false

    return true


func _build_position_command() -> String:
    var cmd := "position startpos" if active_fen.is_empty() else "position fen " + active_fen
    if move_history.size() > 0:
        cmd += " moves " + " ".join(PackedStringArray(move_history))
    return cmd


func _request_legal_moves() -> void:
    legal_moves.clear()
    waiting_for_perft = true
    _send_command(_build_position_command())
    _send_command("go perft 1")


func _send_command(command: String) -> void:
    var result := udp.put_packet(command.to_utf8_buffer())
    if result != OK:
        push_error("[gui] Failed to send UDP packet: " + str(result))


func _initialize_board() -> void:
    board_state.clear()

    for rank in range(8):
        for file in range(8):
            board_state[Vector2i(file, rank)] = ""

    var back_rank: Array[String] = ["R", "N", "B", "Q", "K", "B", "N", "R"]

    for file in range(8):
        board_state[Vector2i(file, 0)] = back_rank[file]
        board_state[Vector2i(file, 1)] = "P"
        board_state[Vector2i(file, 6)] = "p"
        board_state[Vector2i(file, 7)] = back_rank[file].to_lower()


func _configure_squares() -> void:
    if board_grid.get_child_count() != 64:
        push_error("[gui] Board must contain exactly 64 square children.")
        return

    for index in range(board_grid.get_child_count()):
        var square := board_grid.get_child(index) as ColorRect
        if square == null:
            continue

        var visual_row := int(index / 8)
        var file := index % 8
        var rank := 7 - visual_row

        var position := Vector2i(file, rank)
        square.set("square_pos", position)
        square.set("main", self)
        square.mouse_filter = Control.MOUSE_FILTER_STOP

        var piece_tex := square.get_node("PieceTexture") as TextureRect
        if piece_tex != null:
            piece_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE

        # Small filled dot for empty legal destinations.
        var dot := Panel.new()
        dot.name = "LegalDot"
        dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
        dot.add_theme_stylebox_override("panel", dot_style)
        dot.anchor_left = 0.5
        dot.anchor_top = 0.5
        dot.anchor_right = 0.5
        dot.anchor_bottom = 0.5
        dot.offset_left = -14.0
        dot.offset_top = -14.0
        dot.offset_right = 14.0
        dot.offset_bottom = 14.0
        dot.visible = false
        square.add_child(dot)

        # Larger ring around an enemy piece for legal captures.
        var ring := Panel.new()
        ring.name = "LegalRing"
        ring.mouse_filter = Control.MOUSE_FILTER_IGNORE
        ring.add_theme_stylebox_override("panel", ring_style)
        ring.anchor_left = 0.1
        ring.anchor_top = 0.1
        ring.anchor_right = 0.9
        ring.anchor_bottom = 0.9
        ring.offset_left = 0.0
        ring.offset_top = 0.0
        ring.offset_right = 0.0
        ring.offset_bottom = 0.0
        ring.visible = false
        square.add_child(ring)


func _create_test_controls() -> void:
    var controls := HBoxContainer.new()
    controls.name = "TestControls"
    controls.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
    controls.offset_top = -42.0
    controls.offset_bottom = -6.0
    controls.offset_left = 8.0
    controls.offset_right = -8.0
    controls.add_theme_constant_override("separation", 6)
    add_child(controls)

    var title := Label.new()
    title.text = "Test positions:"
    title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    controls.add_child(title)

    _add_test_button(controls, "Standard", "")
    _add_test_button(controls, "Promotion", "7k/P7/8/8/8/8/8/7K b - - 0 1", "h8g8")
    _add_test_button(controls, "Castle short", "4k3/8/8/8/8/8/8/4K2R b K - 0 1", "e8d7")
    _add_test_button(controls, "Castle long", "4k3/8/8/8/8/8/8/R3K3 b Q - 0 1", "e8d7")
    _add_test_button(controls, "En passant", "7k/3p4/8/4P3/8/8/8/7K b - - 0 1", "d7d5")


func _add_test_button(parent: HBoxContainer, label: String, fen: String, black_first_move: String = "") -> void:
    var button := Button.new()
    button.text = label
    button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    button.pressed.connect(func() -> void:
        if waiting_for_engine or waiting_for_perft:
            print("[gui] Wait for the current engine operation before switching positions.")
            return
        if fen.is_empty():
            _load_standard_position()
        else:
            _load_test_position(fen, black_first_move)
    )
    parent.add_child(button)


func _create_promotion_popup() -> void:
    promotion_popup = PopupMenu.new()
    promotion_popup.add_item("Queen", 0)
    promotion_popup.add_item("Rook", 1)
    promotion_popup.add_item("Bishop", 2)
    promotion_popup.add_item("Knight", 3)
    promotion_popup.id_pressed.connect(_on_promotion_selected)
    add_child(promotion_popup)


func _on_promotion_selected(id: int) -> void:
    var suffixes := ["q", "r", "b", "n"]
    if id < 0 or id >= suffixes.size() or pending_promotion_move.is_empty():
        return
    var move: String = pending_promotion_move + str(suffixes[id])
    pending_promotion_move = ""
    if legal_moves.has(move):
        send_player_move(move)


func _load_standard_position() -> void:
    _send_command("stop")
    active_fen = ""
    opening_black_move = ""
    move_history.clear()
    _initialize_board()
    _reset_position_state()


func _load_test_position(fen: String, black_first_move: String) -> void:
    var fields := fen.split(" ", false)
    if fields.size() != 6:
        push_error("[gui] Invalid test-position FEN.")
        return

    var rows := fields[0].split("/")
    if rows.size() != 8 or fields[1] != "b":
        push_error("[gui] Test positions must be valid FENs with Black to move.")
        return

    var next_board: Dictionary = {}
    for rank in range(8):
        for file in range(8):
            next_board[Vector2i(file, rank)] = ""

    for row_index in range(8):
        var file := 0
        var row: String = rows[row_index]
        for char_index in range(row.length()):
            var token := row.substr(char_index, 1)
            if token.is_valid_int():
                file += token.to_int()
            else:
                if not "prnbqkPRNBQK".contains(token) or file >= 8:
                    push_error("[gui] Invalid piece in test-position FEN.")
                    return
                next_board[Vector2i(file, 7 - row_index)] = token
                file += 1
        if file != 8:
            push_error("[gui] Invalid rank in test-position FEN.")
            return

    var white_kings := 0
    var black_kings := 0
    for piece in next_board.values():
        if piece == "K":
            white_kings += 1
        elif piece == "k":
            black_kings += 1
    if white_kings != 1 or black_kings != 1:
        push_error("[gui] Test position must contain one king per side.")
        return

    _send_command("stop")
    board_state = next_board
    active_fen = fen
    opening_black_move = black_first_move
    move_history.clear()
    _reset_position_state()


func _start_black_test_move() -> void:
    if opening_black_move.is_empty() or not legal_moves.has(opening_black_move):
        push_error("[gui] The configured Black opening move is not legal in this test position.")
        opening_black_move = ""
        return

    var move: String = opening_black_move
    opening_black_move = ""
    previous_board = board_state.duplicate(true)
    previous_history = move_history.duplicate()
    waiting_for_engine = true
    engine_timeout_timer = 0.0
    _send_command(_build_position_command())
    _send_command("go searchmoves " + move + " movetime 500")
    print("[gui] Black test move sent: ", move)


func _reset_position_state() -> void:
    selected_square = INVALID_SQUARE
    waiting_for_engine = false
    waiting_for_perft = false
    game_over = false
    engine_timeout_timer = 0.0
    legal_moves.clear()
    pending_promotion_move = ""
    if promotion_popup != null:
        promotion_popup.hide()
    if result_label != null:
        result_label.hide()
    render_board()
    _request_legal_moves()


func _create_result_label() -> void:
    if result_label != null:
        return

    result_label = Label.new()
    result_label.name = "ResultLabel"
    result_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    result_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    result_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
    result_label.add_theme_font_size_override("font_size", 44)
    result_label.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0))
    result_label.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0))
    result_label.add_theme_constant_override("outline_size", 12)
    result_label.visible = false

    add_child(result_label)
    result_label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func _show_game_over(text: String) -> void:
    _create_result_label()
    result_label.text = text
    result_label.visible = true
    print("[gui] Game over: ", text)


func render_board() -> void:
    var destinations := {}
    if selected_square != INVALID_SQUARE:
        destinations = _get_legal_destinations(selected_square)

    for index in range(board_grid.get_child_count()):
        var square := board_grid.get_child(index) as ColorRect
        if square == null:
            continue

        var position: Vector2i = square.get("square_pos")
        var piece := String(board_state.get(position, ""))

        var piece_tex := square.get_node("PieceTexture") as TextureRect
        if piece_tex != null:
            piece_tex.texture = piece_textures.get(piece, null)

        if position == selected_square:
            square.color = SELECTED_COLOR
        elif (position.x + position.y) % 2 == 0:
            square.color = LIGHT_COLOR
        else:
            square.color = DARK_COLOR

        var is_destination: bool = destinations.has(position)
        var has_piece: bool = not piece.is_empty()

        var dot := square.get_node_or_null("LegalDot") as Panel
        if dot != null:
            dot.visible = is_destination and not has_piece

        var ring := square.get_node_or_null("LegalRing") as Panel
        if ring != null:
            ring.visible = is_destination and has_piece


func on_square_clicked(position: Vector2i) -> void:
    if game_over:
        print("[gui] Game is over.")
        return

    if waiting_for_engine or waiting_for_perft:
        print("[gui] Waiting for engine...")
        return

    var clicked_piece := String(board_state.get(position, ""))

    if selected_square == INVALID_SQUARE:
        if _is_player_piece(clicked_piece):
            selected_square = position
            render_board()
        return

    if position == selected_square:
        selected_square = INVALID_SQUARE
        render_board()
        return

    if _is_player_piece(clicked_piece):
        selected_square = position
        render_board()
        return

    var from_uci := _position_to_uci(selected_square)
    var to_uci := _position_to_uci(position)
    var candidate := from_uci + to_uci

    if not legal_moves.has(candidate) and legal_moves.has(candidate + "q"):
        pending_promotion_move = candidate
        promotion_popup.popup_centered()
        return

    if not legal_moves.has(candidate):
        print("[gui] Illegal move rejected: ", candidate)
        selected_square = INVALID_SQUARE
        render_board()
        return

    send_player_move(candidate)


func _is_player_piece(piece: String) -> bool:
    return not piece.is_empty() and piece == piece.to_upper()


func _position_to_uci(position: Vector2i) -> String:
    if position.x < 0 or position.x > 7 or position.y < 0 or position.y > 7:
        return ""
    return FILES.substr(position.x, 1) + str(position.y + 1)


func _uci_to_position(square: String) -> Vector2i:
    if square.length() < 2:
        return INVALID_SQUARE

    var file := FILES.find(square.substr(0, 1))
    var rank := square.substr(1, 1).to_int()

    if file < 0 or file > 7 or rank < 1 or rank > 8:
        return INVALID_SQUARE

    return Vector2i(file, rank - 1)


func _apply_uci_move_to_board(move: String) -> bool:
    if move.length() < 4 or move.length() > 5:
        return false

    var from_position := _uci_to_position(move.substr(0, 2))
    var to_position := _uci_to_position(move.substr(2, 2))

    if from_position == INVALID_SQUARE or to_position == INVALID_SQUARE:
        return false

    var moving_piece := String(board_state.get(from_position, ""))
    if moving_piece.is_empty():
        return false

    # Validate promotion notation before changing the board.
    var promoted_piece := ""
    if move.length() == 5:
        promoted_piece = move.substr(4, 1).to_lower()
        if not ["q", "r", "b", "n"].has(promoted_piece) or moving_piece.to_lower() != "p":
            return false

    # En passant: a pawn may capture diagonally onto an empty square.
    if moving_piece.to_lower() == "p" and from_position.x != to_position.x:
        if String(board_state.get(to_position, "")).is_empty():
            board_state[Vector2i(to_position.x, from_position.y)] = ""

    # Castling: move the rook alongside the king.
    if moving_piece.to_lower() == "k" and abs(to_position.x - from_position.x) == 2:
        var rook_from := Vector2i(7 if to_position.x > from_position.x else 0, from_position.y)
        var rook_to := Vector2i(5 if to_position.x > from_position.x else 3, from_position.y)
        var rook_piece := String(board_state.get(rook_from, ""))
        if not rook_piece.is_empty():
            board_state[rook_from] = ""
            board_state[rook_to] = rook_piece

    board_state[from_position] = ""

    # UCI promotion suffixes are q, r, b, or n.
    if not promoted_piece.is_empty():
        board_state[to_position] = promoted_piece.to_upper() if moving_piece == "P" else promoted_piece
    else:
        board_state[to_position] = moving_piece

    return true


func send_player_move(move: String) -> void:
    if game_over or waiting_for_engine or waiting_for_perft:
        return

    previous_board = board_state.duplicate(true)
    previous_history = move_history.duplicate()

    move_history.append(move)
    if not _apply_uci_move_to_board(move):
        move_history.pop_back()
        return

    selected_square = INVALID_SQUARE
    waiting_for_engine = true
    engine_timeout_timer = 0.0
    render_board()

    _send_command(_build_position_command())
    _send_command("go movetime 500")

    print("[gui] Player move sent: ", move)


func apply_engine_move(move: String) -> void:
    if move.length() < 4:
        return
    if not _apply_uci_move_to_board(move):
        return

    move_history.append(move)
    render_board()
    print("[gui] Engine move applied: ", move)


func _handle_bestmove(line: String) -> void:
    if game_over:
        return

    var parts := line.split(" ", false)
    if parts.size() < 2:
        return

    var move: String = parts[1]

    if move == "(none)" or move == "0000":
        waiting_for_engine = false
        selected_square = INVALID_SQUARE
        render_board()
        _finish_game_with_no_engine_moves()
        return

    apply_engine_move(move)
    waiting_for_engine = false
    engine_timeout_timer = 0.0
    selected_square = INVALID_SQUARE
    render_board()

    _request_legal_moves()


func _finish_game_with_no_engine_moves() -> void:
    game_over = true
    selected_square = INVALID_SQUARE
    render_board()

    if _is_in_check(false):
        _show_game_over("Checkmate — White wins (1-0)")
    else:
        _show_game_over("Stalemate — draw (1/2-1/2)")


func _finish_game_with_no_player_moves() -> void:
    game_over = true
    selected_square = INVALID_SQUARE
    render_board()

    if _is_in_check(true):
        _show_game_over("Checkmate — Black wins (0-1)")
    else:
        _show_game_over("Stalemate — draw (1/2-1/2)")


func _find_king(white: bool) -> Vector2i:
    var target_piece: String = "K" if white else "k"

    for raw_key in board_state.keys():
        var pos: Vector2i = raw_key
        if String(board_state.get(pos, "")) == target_piece:
            return pos

    return INVALID_SQUARE


func _is_in_check(white: bool) -> bool:
    var king_pos: Vector2i = _find_king(white)
    if king_pos == INVALID_SQUARE:
        return false
    return _is_square_attacked(king_pos, not white)


func _on_board(pos: Vector2i) -> bool:
    return pos.x >= 0 and pos.x <= 7 and pos.y >= 0 and pos.y <= 7


func _piece_at(pos: Vector2i) -> String:
    return String(board_state.get(pos, ""))


func _is_square_attacked(target: Vector2i, by_white: bool) -> bool:
    var attacker_pawn: String = "P" if by_white else "p"
    var attacker_knight: String = "N" if by_white else "n"
    var attacker_bishop: String = "B" if by_white else "b"
    var attacker_rook: String = "R" if by_white else "r"
    var attacker_queen: String = "Q" if by_white else "q"
    var attacker_king: String = "K" if by_white else "k"

    # Pawn attacks: white pawns attack toward increasing rank index.
    var pawn_dy: int = -1 if by_white else 1
    for dx in [-1, 1]:
        var px: int = target.x + int(dx)
        var py: int = target.y + pawn_dy
        var p: Vector2i = Vector2i(px, py)
        if _on_board(p) and _piece_at(p) == attacker_pawn:
            return true

    # Knight attacks.
    var knight_offsets: Array[Vector2i] = [
        Vector2i(1, 2), Vector2i(2, 1), Vector2i(-1, 2), Vector2i(-2, 1),
        Vector2i(1, -2), Vector2i(2, -1), Vector2i(-1, -2), Vector2i(-2, -1)
    ]
    for off in knight_offsets:
        var p: Vector2i = target + off
        if _on_board(p) and _piece_at(p) == attacker_knight:
            return true

    # King adjacency.
    var king_offsets: Array[Vector2i] = [
        Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1),
        Vector2i(1, 1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(-1, -1)
    ]
    for off in king_offsets:
        var p: Vector2i = target + off
        if _on_board(p) and _piece_at(p) == attacker_king:
            return true

    # Orthogonal sliders: rook or queen.
    var ortho_dirs: Array[Vector2i] = [
        Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)
    ]
    for dir in ortho_dirs:
        var p: Vector2i = target + dir
        while _on_board(p):
            var piece: String = _piece_at(p)
            if not piece.is_empty():
                if piece == attacker_rook or piece == attacker_queen:
                    return true
                break
            p += dir

    # Diagonal sliders: bishop or queen.
    var diag_dirs: Array[Vector2i] = [
        Vector2i(1, 1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(-1, -1)
    ]
    for dir in diag_dirs:
        var p: Vector2i = target + dir
        while _on_board(p):
            var piece: String = _piece_at(p)
            if not piece.is_empty():
                if piece == attacker_bishop or piece == attacker_queen:
                    return true
                break
            p += dir

    return false