// Test-only HTTP receiver. All requests stay on the canary Docker bridge.
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"time"
)

func main() {
	http.HandleFunc("/capture", func(w http.ResponseWriter, r *http.Request) {
		body, err := io.ReadAll(io.LimitReader(r.Body, 65537))
		if err != nil || len(body) > 65536 || !json.Valid(body) {
			http.Error(w, "invalid JSON", http.StatusBadRequest)
			return
		}
		file, err := os.CreateTemp("/data", ".request-*")
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		defer os.Remove(file.Name())
		_, err = file.Write(body)
		_ = file.Chmod(0644)
		_ = file.Close()
		if err == nil {
			err = os.Rename(file.Name(), fmt.Sprintf("/data/%d-%s.json", time.Now().UnixNano(), file.Name()[len("/data/"):]))
		}
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"ok":true}`))
	})
	log.Fatal(http.ListenAndServe(":8080", nil))
}
