package main

import (
	"embed"
	"encoding/json"
	"fmt"
	"io/fs"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

//go:embed static/*
var staticFiles embed.FS

type Config struct {
	DataFile    string
	RoomName    string
	Rows        []string
	SeatsPerRow int
	ListenAddr  string
}

type Reservation struct {
	Seat      string    `json:"seat"`
	Name      string    `json:"name"`
	CreatedAt time.Time `json:"createdAt"`
}

type Seat struct {
	ID       string `json:"id"`
	Row      string `json:"row"`
	Number   int    `json:"number"`
	Reserved bool   `json:"reserved"`
	Name     string `json:"name,omitempty"`
}

type ReserveRequest struct {
	Seat string `json:"seat"`
	Name string `json:"name"`
}

type RoomInfo struct {
	Name        string   `json:"name"`
	Rows        []string `json:"rows"`
	SeatsPerRow int      `json:"seatsPerRow"`
	Pod         string   `json:"pod"`
}

var (
	cfg     Config
	storeMu sync.Mutex
)

func envOrDefault(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func loadConfig() Config {
	rowsStr := envOrDefault("ROOM_ROWS", "A,B,C,D,E")
	rows := strings.Split(rowsStr, ",")
	for i, r := range rows {
		rows[i] = strings.TrimSpace(r)
	}
	seatsPerRow, err := strconv.Atoi(envOrDefault("SEATS_PER_ROW", "8"))
	if err != nil || seatsPerRow < 1 {
		seatsPerRow = 8
	}
	return Config{
		DataFile:    envOrDefault("DATA_FILE", "/data/reservations.json"),
		RoomName:    envOrDefault("ROOM_NAME", "Konferenzraum A"),
		Rows:        rows,
		SeatsPerRow: seatsPerRow,
		ListenAddr:  envOrDefault("LISTEN_ADDR", ":8080"),
	}
}

func loadReservations() (map[string]Reservation, error) {
	data, err := os.ReadFile(cfg.DataFile)
	if os.IsNotExist(err) {
		return map[string]Reservation{}, nil
	}
	if err != nil {
		return nil, err
	}
	if len(data) == 0 {
		return map[string]Reservation{}, nil
	}
	res := map[string]Reservation{}
	if err := json.Unmarshal(data, &res); err != nil {
		return nil, err
	}
	return res, nil
}

func saveReservations(r map[string]Reservation) error {
	if err := os.MkdirAll(filepath.Dir(cfg.DataFile), 0o755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(r, "", "  ")
	if err != nil {
		return err
	}
	tmp := cfg.DataFile + ".tmp"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, cfg.DataFile)
}

func listSeats(w http.ResponseWriter, _ *http.Request) {
	storeMu.Lock()
	res, err := loadReservations()
	storeMu.Unlock()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}

	seats := []Seat{}
	for _, row := range cfg.Rows {
		for n := 1; n <= cfg.SeatsPerRow; n++ {
			id := fmt.Sprintf("%s%d", row, n)
			s := Seat{ID: id, Row: row, Number: n}
			if r, ok := res[id]; ok {
				s.Reserved = true
				s.Name = r.Name
			}
			seats = append(seats, s)
		}
	}

	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(seats)
}

func reserveSeat(w http.ResponseWriter, r *http.Request) {
	var req ReserveRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, "invalid json", http.StatusBadRequest)
		return
	}
	req.Seat = strings.ToUpper(strings.TrimSpace(req.Seat))
	req.Name = strings.TrimSpace(req.Name)
	if req.Seat == "" || req.Name == "" {
		http.Error(w, "seat and name required", http.StatusBadRequest)
		return
	}
	if !isValidSeat(req.Seat) {
		http.Error(w, fmt.Sprintf("seat %q does not exist", req.Seat), http.StatusBadRequest)
		return
	}

	storeMu.Lock()
	defer storeMu.Unlock()

	res, err := loadReservations()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	if _, ok := res[req.Seat]; ok {
		http.Error(w, fmt.Sprintf("seat %s already reserved", req.Seat), http.StatusConflict)
		return
	}
	res[req.Seat] = Reservation{Seat: req.Seat, Name: req.Name, CreatedAt: time.Now()}
	if err := saveReservations(res); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	log.Printf("reserved: seat=%s name=%s", req.Seat, req.Name)
	w.WriteHeader(http.StatusCreated)
	_ = json.NewEncoder(w).Encode(map[string]string{"seat": req.Seat, "name": req.Name})
}

func cancelReservation(w http.ResponseWriter, r *http.Request) {
	seat := strings.ToUpper(r.PathValue("seat"))

	storeMu.Lock()
	defer storeMu.Unlock()

	res, err := loadReservations()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	if _, ok := res[seat]; !ok {
		http.Error(w, "no such reservation", http.StatusNotFound)
		return
	}
	delete(res, seat)
	if err := saveReservations(res); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	log.Printf("cancelled: seat=%s", seat)
	w.WriteHeader(http.StatusNoContent)
}

func roomInfo(w http.ResponseWriter, _ *http.Request) {
	pod, _ := os.Hostname()
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(RoomInfo{
		Name:        cfg.RoomName,
		Rows:        cfg.Rows,
		SeatsPerRow: cfg.SeatsPerRow,
		Pod:         pod,
	})
}

func healthz(w http.ResponseWriter, _ *http.Request) {
	storeMu.Lock()
	_, err := loadReservations()
	storeMu.Unlock()
	if err != nil {
		http.Error(w, "storage error: "+err.Error(), http.StatusServiceUnavailable)
		return
	}
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte("ok"))
}

func isValidSeat(id string) bool {
	for _, row := range cfg.Rows {
		for n := 1; n <= cfg.SeatsPerRow; n++ {
			if id == fmt.Sprintf("%s%d", row, n) {
				return true
			}
		}
	}
	return false
}

func logRequest(h http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		h.ServeHTTP(w, r)
		log.Printf("%s %s %s", r.Method, r.URL.Path, time.Since(start))
	})
}

func main() {
	cfg = loadConfig()

	if err := os.MkdirAll(filepath.Dir(cfg.DataFile), 0o755); err != nil {
		log.Fatalf("create data dir: %v", err)
	}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/room", roomInfo)
	mux.HandleFunc("GET /api/seats", listSeats)
	mux.HandleFunc("POST /api/reserve", reserveSeat)
	mux.HandleFunc("DELETE /api/reserve/{seat}", cancelReservation)
	mux.HandleFunc("GET /healthz", healthz)

	staticFS, err := fs.Sub(staticFiles, "static")
	if err != nil {
		log.Fatalf("static fs: %v", err)
	}
	mux.Handle("GET /", http.FileServer(http.FS(staticFS)))

	log.Printf("sitzplatz starting: addr=%s room=%q rows=%d seatsPerRow=%d data=%s",
		cfg.ListenAddr, cfg.RoomName, len(cfg.Rows), cfg.SeatsPerRow, cfg.DataFile)
	log.Fatal(http.ListenAndServe(cfg.ListenAddr, logRequest(mux)))
}
