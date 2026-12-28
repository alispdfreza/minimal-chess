# Minimal Chess

A lightweight chess game built with **Godot 4.3**, **GDScript**, **Python**, and the **Stockfish** chess engine.

The Godot application provides the chessboard and player interface. A small Python bridge connects the game to Stockfish over a local UDP socket and forwards UCI commands and engine responses.

## Features

- Interactive 8×8 chessboard.
- Legal move highlighting and move validation powered by Stockfish.
- Play against the Stockfish engine.
- Built-in test positions for promotion, castling, and en passant.
- Promotion picker for queen, rook, bishop, or knight.
- Engine responses and move generation through the UCI protocol.
- Piece textures for both sides.
- Checkmate and stalemate detection.
- Local communication over UDP on `127.0.0.1:7070`.

## Project structure

```text
minimal-chess/
├── bridge/
│   └── uci_bridge.py       # Python UDP ↔ UCI bridge
├── engine/
│   └── stockfish           # Stockfish executable (not included)
├── godot/
│   ├── assets/
│   │   └── pieces/         # Chess piece textures
│   ├── main.gd             # Game logic and UI behavior
│   ├── main.gd.uid
│   ├── main.tscn           # Main scene and board squares
│   ├── project.godot       # Godot project configuration
│   ├── square.gd           # Board square interaction
│   └── square.gd.uid
└── .gitignore
```

## Requirements

- [Godot 4.3](https://godotengine.org/) (or a compatible Godot 4.x release).
- Python 3.
- [Stockfish](https://stockfishchess.org/).

## Setup

1. Clone the repository:

   ```bash
   git clone https://github.com/alispdfreza/minimal-chess.git
   cd minimal-chess
   ```

2. Download a Stockfish build for your operating system from the [official Stockfish website](https://stockfishchess.org/download/).

3. Create an `engine` directory in the repository root and place the Stockfish executable there. The bridge currently expects this exact path:

   ```text
   minimal-chess/
   └── engine/
       └── stockfish
   ```

   On Linux or macOS, make the executable runnable if necessary:

   ```bash
   chmod +x engine/stockfish
   ```

   The engine binary is intentionally not committed to this repository. The bridge resolves `engine/stockfish` relative to `bridge/uci_bridge.py`, so it can be launched from any working directory. If your downloaded binary has a different name or path (for example, on Windows), update `ENGINE_PATH` near the top of `bridge/uci_bridge.py`.

## Run

Start the Python bridge from the repository root:

```bash
python bridge/uci_bridge.py
```

Keep that terminal open. In a second terminal, launch the Godot project:

```bash
godot --path godot
```

You can also open the `godot/` directory in the Godot editor and run the main scene.

At the bottom of the board, use **Test positions** to load a ready-made scenario. In each test, Black makes a prepared opening move first, then you play White: **Promotion** lets you promote the pawn on a7; **Castle short** and **Castle long** let you test kingside and queenside castling; and **En passant** has Black advance the d-pawn two squares so you can capture it en passant. The opening moves are constrained to keep each demonstration reproducible, after which Stockfish responds normally. Choose the promotion piece from the popup when a pawn reaches the last rank. Select **Standard** to return to a normal game.

The bridge listens on `127.0.0.1:7070` and waits for the Godot client to send its first UCI command. Start the bridge before launching the game.

## How it works

1. Godot initializes the board and opens a local UDP connection.
2. The game sends UCI commands to the Python bridge.
3. The bridge starts Stockfish and forwards commands to its standard input.
4. Stockfish responses are read by the bridge and sent back to Godot over UDP.
5. Godot updates the board and requests legal moves using Stockfish's `go perft 1` command.

The bridge is designed for one local game client at a time.

## Configuration

- **UDP address:** `127.0.0.1`
- **UDP port:** `7070`
- **Engine executable:** `engine/stockfish` (resolved relative to `bridge/uci_bridge.py`)
- **Godot main scene:** `res://main.tscn`

## Development notes

- Keep Godot's generated `.godot/` cache out of version control.
- Keep local engine binaries and temporary files out of version control.
- The `.uid` files are Godot resource identifiers; keep them alongside their corresponding scripts.
- If you change the bridge's port or address, update the matching constants in `godot/main.gd`.

## License

No license has been specified for this repository yet. Until one is added, all rights remain with the respective copyright holder(s).
