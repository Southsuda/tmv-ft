"""Dumb TCP listener that logs whatever connects to it.

Used to answer one question about the SwarmCloud engine: does it honour
`P2P_ANNOUNCE` / `P2P_SIGNAL`? Point both at this listener and watch whether the
engine knocks; anything it sends is printed as printable text plus a hex head.

    python tool/p2p_listen.py 8099
"""
import socket
import sys
import threading
import time

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8099


def handle(conn: socket.socket, addr):
    conn.settimeout(4)
    stamp = time.strftime("%H:%M:%S")
    try:
        try:
            data = conn.recv(2048)
        except socket.timeout:
            data = b""
        printable = "".join(
            chr(b) if 32 <= b < 127 else "." for b in data[:400]
        )
        print(f"[{stamp}] CONNECT {addr[0]}:{addr[1]} {len(data)}B", flush=True)
        if data:
            print(f"           text: {printable}", flush=True)
            print(f"           hex : {data[:48].hex()}", flush=True)
    except Exception as exc:  # noqa: BLE001 - a logger never dies
        print(f"[{stamp}] ERR {addr}: {exc}", flush=True)
    finally:
        # A TLS client will wait for a ServerHello; a plain-HTTP client waits for
        # a response. Either way, closing after a beat gives us the handshake
        # attempt without pretending to be a real server.
        time.sleep(1.5)
        try:
            conn.close()
        except OSError:
            pass


def main():
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", PORT))
    srv.listen(16)
    print(f"listening on 0.0.0.0:{PORT}", flush=True)
    while True:
        conn, addr = srv.accept()
        threading.Thread(target=handle, args=(conn, addr), daemon=True).start()


if __name__ == "__main__":
    main()
