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
| Kette `allow` | Freigaben für einzelne Quellnetze (`ip saddr { … } meta l4proto tcp ct original proto-dst 9000 accept`) |
| Kette `egress` | ausgehend aus rootful Container-Netzen; leer = zu |
| `redirect_tcp`, `redirect_udp` | Umleitung < 1024 auf hohe Ports rootless Dienste (`{ 25 : 2525 }`), eingehend und lokal |
| `nat_prerouting`, `nat_output` | eigene `dnat`-Regeln für Dienste, die nur auf einer Adresse lauschen (Podman-`PublishPort`) |

Die Mengen haben **kein** `auto-merge` (ab 0.4.0). Mit `auto-merge` scheitert nft (bis mindestens 1.1.6) beim Laden, wenn ein Snippet einen Port **neben** einem früheren Eintrag derselben Menge einträgt und dazwischen eine andere Menge Elemente bekommt (z. B. `465` aus exposure, dann `internal_udp`, dann `464` von havora-identity: „File exists“). Derselbe Port oder Bereich in mehreren Snippets ist erlaubt, ebenso benachbarte Ports. Sich teilweise überlappende Bereiche (z. B. `50000-50100` und `50050-50200`) weist nft ab („conflicting intervals“); dann bleibt der alte Stand aktiv.

- Geprüft wird der **ursprüngliche** Zielport (`ct original proto-dst`): nach der Umleitung ist 25 offen, der hohe Port 2525 von außen aber nicht.
- `havora-firewall.service` prüft vor dem Laden (`nft -c`), `reload` lädt neu, `stop` lässt die Tabelle bewusst stehen.
- Das Paket aktiviert die Unit **nicht**; das macht `havora apply`, sobald der Zugang als Snippet vorliegt.
- Debians `nftables.service` beginnt mit `flush ruleset` und bleibt deshalb deaktiviert.
- Bedient wird die Firewall mit `havora firewall` (Paket `havora-core`): Freigaben stehen in der Antwortdatei (`firewall.rules`, `firewall.egress`), `havora apply` erzeugt daraus `/etc/havora/firewall.d/90-rules.nft`.

## Container-Ports und Netavark

nftables wertet jede Basiskette an einem Hook aus. Ein Paket kommt nur durch, wenn **keine** Tabelle es verwirft. Die Tabelle `inet netavark` von Podman (Policy `accept`) kann also nichts erlauben, was `inet host` (Policy `drop`) verwirft. Netavarks Tabelle fasst havora nicht an, `inet host` ergänzt die nötigen Freigaben selbst:

| Fall | Weg des Pakets | Was gilt in `inet host` |
|---|---|---|
| Dienst auf dem Host bzw. mit `Network=host` | `input` | `public_*`, `internal_*`, Kette `allow` (gemeinsame Kette `services`) |
| rootless Container mit veröffentlichtem Port (pasta, rootlessport) | `input`: pasta lauscht mit einem Socket des Hosts | wie oben; Modul-Container veröffentlichen nur auf 127.0.0.1 (Loopback ist offen) |
| rootful Container mit veröffentlichtem Port (Netavark, z. B. `podman compose` als root) | `prerouting`: DNAT in `inet netavark` auf die Container-Adresse, dann `forward` | `forward`: nur Verkehr mit `ct status dnat` springt in `services`, verglichen wird der **ursprüngliche** Port (`ct original proto-dst`). Dieselbe Freigabe öffnet also Host- und Container-Port |
| rootful Container nach außen | `forward` von der Brücke `podman*` | Kette `egress`, Standard leer (zu); `havora firewall egress on` trägt `iifname "podman*" oifname != "podman*" accept` ein |
| rootful Container fragt DNS (aardvark-dns auf der Brücke) | `input` von `podman*`, Port 53 | immer offen, nur auf den Brücken |
| rootless Container nach außen | `output`: pasta verbindet mit Sockets des Hosts | offen (Policy `accept` in `output`) |
| rootful Container zu einem Dienst des Hosts | `input` von `podman*` | zu; bei Bedarf `havora firewall allow <port> --from 10.88.0.0/16` |

Was ein `havora firewall allow` damit bewirkt:

- `allow 8080/tcp` (intern): `internal_tcp { 8080 }`. Gilt für einen Dienst des Hosts, einen rootless Container mit `-p 8080:…` und einen rootful Container mit `-p 8080:…`, jeweils aus WireGuard und `access.internal_networks`.
- `allow 8080/tcp --public`: `public_tcp { 8080 }`, von überall.
- `allow 8080/tcp --from 192.168.200.0/24`: Regel in `allow`, nur aus diesem Netz.
- Durchleiten ohne DNAT (der Server als Router) bleibt zu; ein auf `0.0.0.0` veröffentlichter, nicht freigegebener Port eines rootful Containers auch.

Anlass war ein rootful Compose-Stack mit Port 8080: Der Port war von außen zu (forward, Policy drop) und die Container kamen nicht nach außen (ebenfalls forward). DNS über aardvark-dns scheiterte an `input`.

Beispiele: `examples/`, Details: `man havora-firewall`.

## Tests

```
tests/run-in-container.sh   # shellcheck, Paketbau, lintian, Installation, systemd-analyze, Laden mit Beispielen
tests/functional.sh         # rootless Podman-Netz: Server, externer und interner Client
```

`functional.sh` prüft: Umleitung 25 → 2525 von außen und lokal (IPv4, IPv6, Loopback), hoher Port direkt gesperrt, nicht freigegebene Ports gesperrt, interne Ports nur aus internen Netzen, `dnat` auf einen adressgebundenen Dienst (eingehend und lokal), fehlerhaftes Snippet abgewiesen ohne Änderung, Neuladen ohne doppelte Regeln. Dazu ein nachgebildeter rootful Container (Netz-Namensraum hinter der Brücke `podman9`, DNAT und Masquerade wie Netavark): veröffentlichter Port ohne Freigabe zu, öffentlich, intern und je Quellnetz freigegeben, DNS an die Brücke, ausgehend ohne und mit `egress`, benachbarte Ports aus verschiedenen Snippets mit einer anderen Menge dazwischen (Regressionstest zu `auto-merge`), doppelte Einträge, überlappende Bereiche abgewiesen ohne Änderung. `KEEP=1` lässt die Container zur Fehlersuche stehen.

Auf einer Debian-13-VM (Sandbox, 2026-10-22) ✅: Paket installiert, Unit danach deaktiviert; mit Zugangs-Snippet aktiviert → intern 22/80 offen, extern nur der öffentliche Port, nicht freigegebene Ports zu; nach Neustart lädt die Firewall vor `network-pre.target` (vor systemd-networkd) mit identischem Ergebnis; `systemctl reload` mit kaputtem Snippet scheitert, alter Stand bleibt aktiv; `stop` lässt die Tabelle stehen.

## Zielgruppe und bestimmungsgemäße Verwendung

Havora Workspace ist eine Software für Unternehmen, Selbstständige und Organisationen (Unternehmer im Sinne von § 14 BGB). Sie ist dafür bestimmt, von fachkundigem Personal oder einem IT-Dienstleister auf einem eigenen Server installiert und betrieben zu werden, und ausschließlich für berufliche Zwecke gedacht. Ein Angebot an Verbraucher besteht nicht.

Der Quellcode in diesem Repository wird unentgeltlich unter der AGPL-3.0-or-later veröffentlicht, ohne Gewährleistung im Rahmen dieser Lizenz. Wer die Software aus diesem Repository selbst installiert und betreibt, tut das in eigener Verantwortung; Support, Updates und Betrieb sind nur Gegenstand eines gesonderten Vertrags mit Spille IT Solutions oder einem anderen Dienstleister.

Eine Haftung ist ausgeschlossen, soweit dies gesetzlich zulässig ist; die zwingende gesetzliche Haftung, insbesondere nach dem Produkthaftungsgesetz, bleibt unberührt.

### Sicherheitsregeln

Der Betrieb setzt voraus, dass der Betreiber diese Regeln einhält:

- Betrieb nur mit eingerichteter und regelmäßig geprüfter Datensicherung.
- Automatische Updates und Snapshots nicht abschalten.
- Dienste nur bewusst nach außen freigeben.

Einzelheiten stehen im Handbuch für Administratoren unter „Sicherheitskonzept“ (freehold-docs: `handbuch/admin/sicherheitskonzept.md`).

### Sicherheitslücken melden

Vermutete Sicherheitslücken bitte vertraulich an security@havora-it.de melden, nicht als öffentliches Ticket. Ablauf und unterstützte Versionen stehen in [SECURITY.md](SECURITY.md).

### Intended use

Havora Workspace is intended for businesses, self-employed professionals and organisations, for professional use only, installed and operated by qualified staff or an IT service provider. It is not offered to consumers. The source code is published free of charge under AGPL-3.0-or-later without warranty as set out in that licence; self-installation from this repository is at your own responsibility. Liability is excluded to the extent permitted by law; mandatory statutory liability, in particular under product liability law, remains unaffected.

Security rules for operators: run the server only with a configured and regularly tested backup; do not disable automatic updates and snapshots; expose services to the internet only deliberately. Details: administrator handbook, “Security concept” (freehold-docs: `handbuch/admin/sicherheitskonzept.md`).

Please report suspected vulnerabilities privately to security@havora-it.de, not as a public issue; see [SECURITY.md](SECURITY.md).

## Lizenz

AGPL-3.0-or-later
