"""listen.py <port|ipv4:port> …: lauscht (ohne Adresse auf allen) und antwortet "ok <port>"."""
import socket
import sys
import threading


def serve(spec):
    addr, _, port = spec.rpartition(":")
    port = int(port)
    if addr:
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind((addr, port))
    else:
        s = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
        s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("::", port))
    s.listen()
    while True:
        conn, _ = s.accept()
        conn.sendall(f"ok {port}\n".encode())
        conn.close()


for p in sys.argv[1:]:
    threading.Thread(target=serve, args=(p,), daemon=True).start()
threading.Event().wait()
