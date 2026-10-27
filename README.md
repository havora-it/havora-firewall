# havora-firewall

Repo `freehold-firewall` (interner Codename, siehe `freehold-docs/architektur/repos.md`).

Host-Firewall von Havora Workspace: natives nftables, deklarativ, eigene Tabelle `inet host`, Policy drop für `input` und `forward`. Netavark- und CrowdSec-Tabellen bleiben unberührt.

## Aufbau

- `share/host.nft` → `/usr/share/havora-firewall/host.nft`: ersetzt die Tabelle atomar (`destroy table` + Neuaufbau in einer Transaktion). Ein fehlerhaftes Snippet lässt den alten Stand aktiv.
- Snippets der Module in `/etc/havora/firewall.d/*.nft`, nur `add element`/`add rule` auf die Mengen und Ketten der Tabelle:

| Objekt | Zweck |
|---|---|
| `public_tcp`, `public_udp` | öffentliche Ports (so, wie der Client sie anspricht) |
| `internal_tcp`, `internal_udp` | Ports nur für interne Quellen (Vorgabe: 22) |
| `internal_ifaces`, `internal_v4`, `internal_v6` | was als intern gilt: `wg0`, beim Selfhosting das LAN |
| `redirect_tcp`, `redirect_udp` | Umleitung < 1024 auf hohe Ports rootless Dienste (`{ 25 : 2525 }`), eingehend und lokal |
| `nat_prerouting`, `nat_output` | eigene `dnat`-Regeln für Dienste, die nur auf einer Adresse lauschen (Podman-`PublishPort`) |

- Geprüft wird der **ursprüngliche** Zielport (`ct original proto-dst`): nach der Umleitung ist 25 offen, der hohe Port 2525 von außen aber nicht.
- `havora-firewall.service` prüft vor dem Laden (`nft -c`), `reload` lädt neu, `stop` lässt die Tabelle bewusst stehen.
- Das Paket aktiviert die Unit **nicht**; das macht `havora apply`, sobald der Zugang als Snippet vorliegt.
- Debians `nftables.service` beginnt mit `flush ruleset` und bleibt deshalb deaktiviert.

Beispiele: `examples/`, Details: `man havora-firewall`.

## Tests

```
tests/run-in-container.sh   # shellcheck, Paketbau, lintian, Installation, systemd-analyze, Laden mit Beispielen
tests/functional.sh         # rootless Podman-Netz: Server, externer und interner Client
```

`functional.sh` prüft: Umleitung 25 → 2525 von außen und lokal (IPv4, IPv6, Loopback), hoher Port direkt gesperrt, nicht freigegebene Ports gesperrt, interne Ports nur aus internen Netzen, `dnat` auf einen adressgebundenen Dienst (eingehend und lokal), fehlerhaftes Snippet abgewiesen ohne Änderung, Neuladen ohne doppelte Regeln.

Auf einer Debian-13-VM (Sandbox, 2026-10-22) ✅: Paket installiert, Unit danach deaktiviert; mit Zugangs-Snippet aktiviert → intern 22/80 offen, extern nur der öffentliche Port, nicht freigegebene Ports zu; nach Neustart lädt die Firewall vor `network-pre.target` (vor systemd-networkd) mit identischem Ergebnis; `systemctl reload` mit kaputtem Snippet scheitert, alter Stand bleibt aktiv; `stop` lässt die Tabelle stehen.

## Lizenz

AGPL-3.0-or-later
