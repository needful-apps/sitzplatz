# Sitzplatz — Demo-Anwendung für den Kubernetes-Kurs

Kleine Sitzplatzreservierungs-App. Bewusst minimal gehalten, damit sie die
wichtigsten Kubernetes-Konzepte sauber demonstriert:

| Kubernetes-Konzept | Wie diese App es zeigt |
|--------------------|------------------------|
| **Deployment / Pod** | Single-Binary in einem Container, beliebig skalierbar |
| **Service** | HTTP auf `:8080`, klassischer ClusterIP davor |
| **ConfigMap** | `ROOM_NAME`, `ROOM_ROWS`, `SEATS_PER_ROW` per Env-Variable |
| **PersistentVolumeClaim** | Reservierungen werden in `/data/reservations.json` persistiert |
| **Liveness / Readiness Probe** | `/healthz` prüft Storage |
| **Skalierung sichtbar machen** | UI zeigt unten den **Pod-Hostname**, der die Anfrage beantwortet hat |
| **Ingress** | HTTP-Endpunkt, kann per `host:` per Ingress freigegeben werden |

## Architektur

- **Backend**: Go 1.22+ (`net/http`-ServeMux mit Method-Routing), keine
  externen Go-Module
- **Frontend**: vanilla HTML/JS, ins Binary embedded (`embed.FS`)
- **Storage**: JSON-Datei (atomic write via `rename`, in-process Mutex)
- **Final-Image**: alpine + 1 Binary, läuft als `uid=1000`

## Lokal starten

### Variante A — direkt mit Go

```bash
cd apps/sitzplatz
DATA_FILE=./data/reservations.json \
ROOM_NAME="Lokaler Test" \
ROOM_ROWS="A,B,C" \
SEATS_PER_ROW=5 \
go run .
# → http://localhost:8080
```

### Variante B — Container mit Podman

```bash
cd apps/sitzplatz
podman build -t localhost/sitzplatz:dev .
podman run --rm -p 8080:8080 \
  -e ROOM_NAME="Konferenzraum Karl" \
  -e ROOM_ROWS="A,B,C,D,E" \
  -e SEATS_PER_ROW=8 \
  -v sitzplatz-data:/data \
  localhost/sitzplatz:dev
```

### Variante C — Compose

```bash
cd apps/sitzplatz
podman compose up --build
```

## Build für die Lab-VMs

Die Hetzner-Lab-VMs sind **x86_64**. Auf Apple Silicon (arm64) deshalb
explizit cross-bauen und in eine Registry pushen, die die VMs erreichen
können — z. B. Docker Hub oder GHCR.

```bash
podman build --platform=linux/amd64 -t docker.io/<user>/sitzplatz:0.1 .
podman push docker.io/<user>/sitzplatz:0.1
```

Auf der Lab-VM dann im Manifest referenzieren:

```yaml
image: docker.io/<user>/sitzplatz:0.1
```

## Konfiguration (Env-Variablen)

| Name | Default | Zweck |
|------|---------|-------|
| `ROOM_NAME` | `Konferenzraum A` | wird in der Kopfzeile angezeigt |
| `ROOM_ROWS` | `A,B,C,D,E` | Komma-getrennte Reihennamen |
| `SEATS_PER_ROW` | `8` | Plätze pro Reihe |
| `DATA_FILE` | `/data/reservations.json` | Pfad der Persistenz-Datei |
| `LISTEN_ADDR` | `:8080` | Adresse, auf der gelauscht wird |

## HTTP-Endpunkte

| Methode | Pfad | Bedeutung |
|---------|------|-----------|
| `GET` | `/` | HTML-Frontend (eingebettet) |
| `GET` | `/api/room` | Saalinfo + Pod-Hostname |
| `GET` | `/api/seats` | alle Sitze mit Reservierungs-Status |
| `POST` | `/api/reserve` | Body `{"seat":"A1","name":"Stefan"}` |
| `DELETE` | `/api/reserve/{seat}` | Reservierung löschen |
| `GET` | `/healthz` | `200 ok` wenn Storage erreichbar |

## Was die App **nicht** macht (bewusst)

- **Keine Auth** — jeder kann alle Reservierungen löschen
- **Keine echte DB** — JSON-Datei, ein Prozess. Beim Skalieren auf
  `replicas: 2` ohne `ReadWriteMany`-Volume gewinnt der zuletzt
  schreibende Pod (gute Lehrstunde für `accessModes`).
- **Keine Migrations** — JSON-Datei verträgt schema-Changes nicht
  automatisch

Diese Lücken sind **Lehrmaterial**, keine TODOs.
