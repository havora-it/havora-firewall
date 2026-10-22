"""probe.py <host> <port>: Exit 0 und Ausgabe der Antwort, wenn erreichbar."""
import socket
import sys

try:
    with socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=2) as s:
        print(s.recv(64).decode().strip())
except OSError as e:
    print(f"nicht erreichbar: {e}")
    sys.exit(1)
