import socket
import subprocess
import threading
import sys
from pathlib import Path


UDP_PORT = 7070
BRIDGE_DIR = Path(__file__).resolve().parent
ENGINE_PATH = BRIDGE_DIR.parent / "engine" / "stockfish"


def write_command(engine, command):
    """Write one UCI command to Stockfish stdin."""
    if engine.poll() is not None:
        print("[bridge] Stockfish process is no longer running.", flush=True)
        return False

    try:
        if engine.stdin is None:
            print("[bridge] Stockfish stdin is unavailable.", flush=True)
            return False

        print(f"[udp->engine] {command}", flush=True)
        engine.stdin.write(command + "\n")
        engine.stdin.flush()
        return True

    except (BrokenPipeError, OSError) as exc:
        print(f"[bridge] Failed to write to Stockfish: {exc}", flush=True)
        return False


def read_engine_stdout(engine, udp_socket, client_address):
    """Forward important Stockfish lines, batching perft output."""
    if engine.stdout is None:
        return

    pending = []

    try:
        for raw_line in engine.stdout:
            line = raw_line.rstrip("\r\n")

            if not line:
                continue

            # Drop noisy search info and startup option lines.
            if line.startswith("info "):
                continue
            if line.startswith(("id ", "option ")):
                continue

            pending.append(line)

            # Flush on terminating lines: bestmove, perft completion, handshake.
            if (
                line.startswith("bestmove")
                or line.startswith("Nodes searched:")
                or line in ("uciok", "readyok")
            ):
                payload = "\n".join(pending)
                pending.clear()
                print(f"[engine] {payload}", flush=True)
                try:
                    udp_socket.sendto(payload.encode("utf-8"), client_address)
                except OSError as exc:
                    print(f"[bridge] Failed to send UDP response: {exc}", flush=True)
                    break

    except OSError as exc:
        print(f"[bridge] Error reading Stockfish stdout: {exc}", flush=True)

    print("[bridge] Stockfish stdout reader stopped.", flush=True)


def read_engine_stderr(engine):
    """Read stderr so the subprocess pipe cannot fill up unnoticed."""
    if engine.stderr is None:
        return

    try:
        for raw_line in engine.stderr:
            line = raw_line.rstrip("\r\n")

            if line:
                print(f"[engine] stderr: {line}", flush=True)

    except OSError as exc:
        print(f"[bridge] Error reading Stockfish stderr: {exc}", flush=True)


def stop_engine(engine):
    """Ask Stockfish to quit, then terminate it if necessary."""
    if engine is None:
        return

    if engine.poll() is not None:
        return

    print("[bridge] Stopping Stockfish...", flush=True)

    try:
        if engine.stdin is not None:
            engine.stdin.write("quit\n")
            engine.stdin.flush()
    except (BrokenPipeError, OSError):
        pass

    try:
        engine.wait(timeout=2)

    except subprocess.TimeoutExpired:
        print("[bridge] Stockfish did not exit; sending terminate.", flush=True)
        engine.terminate()

        try:
            engine.wait(timeout=2)

        except subprocess.TimeoutExpired:
            print("[bridge] Stockfish did not terminate; sending kill.", flush=True)
            engine.kill()
            engine.wait()

    print("[bridge] Stockfish stopped.", flush=True)


def main():
    udp_socket = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    engine = None

    try:
        udp_socket.bind(("127.0.0.1", UDP_PORT))
        print(
            f"[bridge] Listening on 127.0.0.1:{UDP_PORT}; waiting for first packet.",
            flush=True
        )

        # The first packet tells the bridge where to send engine responses.
        first_packet, client_address = udp_socket.recvfrom(65535)
        first_command = first_packet.decode("utf-8", errors="replace").strip()

        print(f"[bridge] First client: {client_address}", flush=True)
        print(f"[bridge] First command: {first_command}", flush=True)

        # Resolve paths from this script so the launch directory does not matter.
        try:
            engine = subprocess.Popen(
                [str(ENGINE_PATH)],
                cwd=str(BRIDGE_DIR),
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                bufsize=1
            )

        except OSError as exc:
            print(f"[bridge] Could not start Stockfish: {exc}", flush=True)
            print(
                "[bridge] Check that engine/stockfish exists and is executable.",
                flush=True
            )
            return 1

        print("[bridge] Stockfish process started.", flush=True)

        # One daemon thread forwards stdout to the UDP client.
        stdout_thread = threading.Thread(
            target=read_engine_stdout,
            args=(engine, udp_socket, client_address),
            daemon=True
        )
        stdout_thread.start()

        # Drain stderr separately to avoid blocking the subprocess.
        stderr_thread = threading.Thread(
            target=read_engine_stderr,
            args=(engine,),
            daemon=True
        )
        stderr_thread.start()

        # Forward the first packet after starting Stockfish.
        if not write_command(engine, first_command):
            return 1

        if first_command == "quit":
            print("[bridge] Quit received in first packet.", flush=True)
            return 0

        # A timeout lets the main thread periodically check for shutdown.
        udp_socket.settimeout(0.5)

        while True:
            try:
                packet, sender_address = udp_socket.recvfrom(65535)

            except socket.timeout:
                if engine.poll() is not None:
                    print("[bridge] Stockfish exited.", flush=True)
                    break
                continue

            # This minimal bridge supports one client: the sender of the first packet.
            if sender_address != client_address:
                print(
                    f"[bridge] Ignoring packet from unexpected client {sender_address}.",
                    flush=True
                )
                continue

            command = packet.decode("utf-8", errors="replace").strip()

            if not command:
                continue

            print(f"[bridge] Received UDP command: {command}", flush=True)

            if not write_command(engine, command):
                break

            if command == "quit":
                print("[bridge] Quit command received.", flush=True)
                break

    except KeyboardInterrupt:
        print("\n[bridge] Ctrl+C received.", flush=True)

    except OSError as exc:
        print(f"[bridge] Socket error: {exc}", flush=True)

    finally:
        stop_engine(engine)
        udp_socket.close()
        print("[bridge] UDP socket closed.", flush=True)

    return 0


if __name__ == "__main__":
    sys.exit(main())