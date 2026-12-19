package main

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"strings"
	"testing"
)

func TestWriteWarningsAreReadAndCapped(t *testing.T) {
	path := newSQLiteFile(t)
	mustExec(t, path, "CREATE TABLE t (a INTEGER)")
	db, err := openSQLite(sqliteRequest(path, ""))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	calls := 0
	eng := engine{kindFor: sqliteColumnKind, warnings: func(ctx context.Context, conn execer) []Warning {
		calls++
		if _, ok := conn.(*sql.Conn); !ok {
			t.Errorf("warnings read on %T, want the statement's *sql.Conn", conn)
		}
		list := make([]Warning, maxWarnings+5)
		for i := range list {
			list[i] = Warning{Level: "Warning", Code: 1265, Message: fmt.Sprint(i)}
		}
		return list
	}}

	resp, err := runSQL(db, &Request{SQL: "INSERT INTO t VALUES (1)"}, eng)
	if err != nil {
		t.Fatal(err)
	}
	if resp.Warnings != maxWarnings+5 || len(resp.WarningList) != maxWarnings {
		t.Fatalf("warnings = %d, list = %d, want %d and %d", resp.Warnings, len(resp.WarningList), maxWarnings+5, maxWarnings)
	}

	if _, err := runSQL(db, &Request{SQL: "SELECT a FROM t"}, eng); err != nil {
		t.Fatal(err)
	}
	if calls != 1 {
		t.Errorf("warnings read %d times, want once (writes only)", calls)
	}
}

func TestSQLiteWriteHasNoWarnings(t *testing.T) {
	path := newSQLiteFile(t)
	mustExec(t, path, "CREATE TABLE t (a INTEGER)")
	resp := mustExec(t, path, "INSERT INTO t VALUES (1)")
	if resp.Warnings != 0 || resp.WarningList != nil {
		t.Fatalf("warnings = %d %v, want none", resp.Warnings, resp.WarningList)
	}
}

// Live MySQL: ABCQL_TEST_MYSQL=user:password@127.0.0.1:33060/shop (the docker
// test server).
func TestMySQLWriteWarnings(t *testing.T) {
	dsn := os.Getenv("ABCQL_TEST_MYSQL")
	if dsn == "" {
		t.Skip("ABCQL_TEST_MYSQL not set")
	}
	var user, pass, host, db string
	var port int
	if _, err := fmt.Sscanf(strings.NewReplacer(":", " ", "@", " ", "/", " ").Replace(dsn), "%s %s %s %d %s", &user, &pass, &host, &port, &db); err != nil {
		t.Fatal(err)
	}
	req := &Request{User: user, Password: pass, Host: host, Port: flexInt(port), Database: db, Statements: []Statement{
		{SQL: "CREATE TEMPORARY TABLE abcql_warn (c CHAR(1))"},
		{SQL: "INSERT IGNORE INTO abcql_warn VALUES ('ab'), ('c')"},
	}}
	resp, err := execRequest(req)
	if err != nil {
		t.Fatal(err)
	}
	if resp.Error != "" || len(resp.Results) != 2 {
		t.Fatalf("batch = %+v", resp)
	}
	insert := resp.Results[1]
	if insert.Warnings != 1 || len(insert.WarningList) != 1 || insert.WarningList[0].Code != 1265 {
		t.Fatalf("insert warnings = %d %+v, want one 1265", insert.Warnings, insert.WarningList)
	}
}
