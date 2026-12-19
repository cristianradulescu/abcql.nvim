package main

import (
	"context"
	"database/sql"
	"fmt"
	"strconv"
	"strings"

	_ "github.com/go-sql-driver/mysql"
)

// buildDSN converts a Request's structured connection fields into a
// go-sql-driver/mysql DSN string. Returns the network name to plug into the
// DSN too, since a SOCKS proxy (if configured) is wired in via a custom
// registered network rather than DSN host/port rewriting.
func buildDSN(req *Request, network string) string {
	var b strings.Builder

	if req.User != "" {
		b.WriteString(req.User)
		if req.Password != "" {
			b.WriteString(":")
			b.WriteString(req.Password)
		}
		b.WriteString("@")
	}

	host := req.Host
	if host == "" {
		host = "localhost"
	}
	port := int(req.Port)
	if port == 0 {
		port = 3306
	}

	b.WriteString(network)
	b.WriteString("(")
	b.WriteString(host)
	b.WriteString(":")
	b.WriteString(strconv.Itoa(port))
	b.WriteString(")/")
	b.WriteString(req.Database)

	params := []string{"parseTime=true"}
	// Encrypt unless told otherwise: "preferred" uses TLS when the server offers
	// it (without verifying its certificate) and falls back to plaintext when it
	// doesn't. An explicit tls=... option, tls=false included, wins; tls=true
	// verifies the server and is what production connections should use.
	if _, ok := req.Options["tls"]; !ok {
		params = append(params, "tls=preferred")
	}
	for k, v := range req.Options {
		params = append(params, fmt.Sprintf("%s=%s", k, v))
	}
	b.WriteString("?")
	b.WriteString(strings.Join(params, "&"))

	return b.String()
}

// openMySQL opens a connection pool for the request (through its SOCKS
// proxy, if any). Connecting happens on first use.
func openMySQL(req *Request) (*sql.DB, error) {
	network := "tcp"
	if req.Proxy != nil {
		var err error
		network, err = registerProxyDialer(req.Proxy)
		if err != nil {
			return nil, err
		}
	}

	db, err := sql.Open("mysql", buildDSN(req, network))
	if err != nil {
		return nil, fmt.Errorf("failed to open connection: %w", err)
	}
	return db, nil
}

// execMySQL connects to MySQL, runs the request's SQL, and returns a fully
// populated Response.
func execMySQL(req *Request) (*Response, error) {
	db, err := openMySQL(req)
	if err != nil {
		return nil, err
	}
	defer db.Close()

	return runSQL(db, req, mysqlEngine)
}

var mysqlEngine = engine{kindFor: mysqlColumnKind, warnings: mysqlWarnings}

// mysqlWarnings reads SHOW WARNINGS on the connection that ran the last
// statement (a statement other than SHOW WARNINGS would reset the list).
func mysqlWarnings(ctx context.Context, conn execer) []Warning {
	rows, err := conn.QueryContext(ctx, "SHOW WARNINGS")
	if err != nil {
		return nil
	}
	defer rows.Close()
	list := []Warning{}
	for rows.Next() {
		var w Warning
		if err := rows.Scan(&w.Level, &w.Code, &w.Message); err != nil {
			return nil
		}
		list = append(list, w)
	}
	if rows.Err() != nil {
		return nil
	}
	return list
}

// mysqlColumnKind maps a column's driver type name to the columnKind used for
// formatting. The driver reports binary-collation string types as
// BINARY/VARBINARY/*BLOB and their text counterparts as CHAR/*TEXT.
func mysqlColumnKind(ct *sql.ColumnType) columnKind {
	return columnKindFor(ct.DatabaseTypeName())
}

func columnKindFor(typeName string) columnKind {
	switch typeName {
	case "BINARY", "VARBINARY", "TINYBLOB", "BLOB", "MEDIUMBLOB", "LONGBLOB", "GEOMETRY":
		return kindBinary
	case "BIT":
		return kindBit
	case "DATE":
		return kindDate
	default:
		return kindText
	}
}
