package main

import (
	"bytes"
	"database/sql"
	"os"
	"path/filepath"
	"testing"
)

// The committed examples/showcase.db must be what the generator produces now: regenerate it with
// `make example-db` after changing the generator (or bumping modernc.org/sqlite).
func TestShowcaseMatchesCommittedFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "showcase.db")
	size, err := writeShowcase(path, showcaseMaxBytes)
	if err != nil {
		t.Fatal(err)
	}
	if size > showcaseMaxBytes {
		t.Fatalf("size %d over %d", size, showcaseMaxBytes)
	}
	got, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	want, err := os.ReadFile("../../../examples/showcase.db")
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, want) {
		t.Fatal("examples/showcase.db is out of date: run make example-db")
	}

	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var tables, views, wideCols int
	if err := db.QueryRow("SELECT COUNT(*) FILTER (WHERE type = 'table'), COUNT(*) FILTER (WHERE type = 'view') FROM sqlite_master").Scan(&tables, &views); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow("SELECT COUNT(*) FROM pragma_table_info('wide_everything')").Scan(&wideCols); err != nil {
		t.Fatal(err)
	}
	if tables != 151 || views != 4 || wideCols != 30 {
		t.Errorf("tables = %d, views = %d, wide_everything columns = %d", tables, views, wideCols)
	}
}

func TestShowcaseForeignKeysHold(t *testing.T) {
	path := filepath.Join(t.TempDir(), "showcase.db")
	if _, err := writeShowcase(path, showcaseMaxBytes); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	rows, err := db.Query("PRAGMA foreign_key_check")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	if rows.Next() {
		var table string
		var rowid, parent, fk any
		_ = rows.Scan(&table, &rowid, &parent, &fk)
		t.Errorf("foreign key violation in %s (row %v -> %v)", table, rowid, parent)
	}
}

func TestSingular(t *testing.T) {
	for in, want := range map[string]string{"dependencies": "dependency", "users": "user", "software": "software", "slas": "sla"} {
		if got := singular(in); got != want {
			t.Errorf("singular(%q) = %q, want %q", in, got, want)
		}
	}
}
