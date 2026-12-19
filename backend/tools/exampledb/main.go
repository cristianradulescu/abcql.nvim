// Command exampledb generates the example databases used for trying abcql.nvim by hand and by
// the live tests: a small SQLite file with many tables and one wide table (committed as
// examples/showcase.db), and the "shop" MySQL database loaded into the docker test server
// (`make test-db-up`). The data comes from a fixed seed, so every run produces the same rows.
//
//	go run ./tools/exampledb sqlite ../examples/showcase.db
//	go run ./tools/exampledb mysql -host 127.0.0.1 -port 33060 -password rootpassword -grant dbuser
package main

import (
	"flag"
	"fmt"
	"os"
)

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "exampledb:", err)
		os.Exit(1)
	}
}

func run(args []string) error {
	if len(args) == 0 {
		return fmt.Errorf("usage: exampledb sqlite <file> | exampledb mysql [flags]")
	}
	switch args[0] {
	case "sqlite":
		fs := flag.NewFlagSet("sqlite", flag.ContinueOnError)
		maxBytes := fs.Int64("max-bytes", showcaseMaxBytes, "fail when the file comes out larger")
		if err := fs.Parse(args[1:]); err != nil {
			return err
		}
		if fs.NArg() != 1 {
			return fmt.Errorf("usage: exampledb sqlite [-max-bytes n] <file>")
		}
		size, err := writeShowcase(fs.Arg(0), *maxBytes)
		if err != nil {
			return err
		}
		fmt.Printf("wrote %s (%d tables, %d KiB)\n", fs.Arg(0), len(showcaseTables())+1, size/1024)
		return nil
	case "mysql":
		fs := flag.NewFlagSet("mysql", flag.ContinueOnError)
		opts := mysqlOptions{}
		fs.StringVar(&opts.Host, "host", "127.0.0.1", "server host")
		fs.IntVar(&opts.Port, "port", 33060, "server port")
		fs.StringVar(&opts.User, "user", "root", "an account allowed to create databases and grant")
		fs.StringVar(&opts.Password, "password", "", "password of -user")
		fs.StringVar(&opts.Database, "database", "shop", "database to (re)create")
		fs.StringVar(&opts.Grant, "grant", "", "account given ALL on the database and PROCESS (for persistent sessions)")
		fs.BoolVar(&opts.Force, "force", false, "rebuild even when the database is up to date")
		if err := fs.Parse(args[1:]); err != nil {
			return err
		}
		return loadShop(opts)
	default:
		return fmt.Errorf("unknown target %q (want sqlite or mysql)", args[0])
	}
}
