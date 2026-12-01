package dialect

import (
	"context"
	"fmt"
	"sync"
	"time"
)

// Snapshot is everything the language server's schema cache holds.
type Snapshot struct {
	Databases []string `json:"databases"`
	// Tables by database.
	Tables map[string][]string `json:"tables"`
	// Columns by "database.table"; every table listed has an entry.
	Columns map[string][]Column `json:"columns"`
	// Constraints by "database.table", for tables with key constraints.
	Constraints map[string]*Constraints `json:"constraints"`
	// Errors by database: its tables or columns could not be loaded.
	Errors   map[string]string `json:"errors"`
	LoadedAt int64             `json:"loaded_at"`
}

// SnapshotOptions tune TakeSnapshot.
type SnapshotOptions struct {
	// Only, when set, are the databases to load instead of listing them.
	Only []string
	// Parallel bounds how many databases load at once (default 4).
	Parallel int
	// Timeout bounds each step (listing, and each database's load); 0 means none.
	Timeout time.Duration
}

func withTimeout(ctx context.Context, d time.Duration) (context.Context, context.CancelFunc) {
	if d <= 0 {
		return context.WithCancel(ctx)
	}
	return context.WithTimeout(ctx, d)
}

// TakeSnapshot loads every database's tables, columns and constraints, a few
// databases at a time. Failing to list the databases is an error; a database
// whose tables or columns fail is reported in Errors and the rest still load.
// Constraints are best effort.
func TakeSnapshot(ctx context.Context, d Dialect, q Querier, current string, opts SnapshotOptions) (*Snapshot, error) {
	snap := &Snapshot{
		Databases:   []string{},
		Tables:      map[string][]string{},
		Columns:     map[string][]Column{},
		Constraints: map[string]*Constraints{},
		Errors:      map[string]string{},
		LoadedAt:    time.Now().Unix(),
	}

	if opts.Only != nil {
		snap.Databases = append(snap.Databases, opts.Only...)
	} else {
		listCtx, cancel := withTimeout(ctx, opts.Timeout)
		dbs, err := d.Databases(listCtx, q, current)
		cancel()
		if err != nil {
			return nil, err
		}
		for _, db := range dbs {
			snap.Databases = append(snap.Databases, db.Name)
		}
	}

	parallel := opts.Parallel
	if parallel <= 0 {
		parallel = 4
	}
	var mu sync.Mutex
	var wg sync.WaitGroup
	sem := make(chan struct{}, parallel)
	for _, db := range snap.Databases {
		wg.Add(1)
		sem <- struct{}{}
		go func() {
			defer wg.Done()
			defer func() { <-sem }()
			dbCtx, cancel := withTimeout(ctx, opts.Timeout)
			defer cancel()
			loadDatabase(dbCtx, d, q, db, snap, &mu)
		}()
	}
	wg.Wait()
	return snap, nil
}

func loadDatabase(ctx context.Context, d Dialect, q Querier, db string, snap *Snapshot, mu *sync.Mutex) {
	fail := func(msg string) {
		mu.Lock()
		snap.Errors[db] = msg
		mu.Unlock()
	}

	tables, err := d.Tables(ctx, q, db)
	if err != nil {
		fail(fmt.Sprintf("Failed to load tables for database '%s': %s", db, err))
		return
	}
	names := make([]string, 0, len(tables))
	for _, t := range tables {
		names = append(names, t.Name)
	}
	mu.Lock()
	snap.Tables[db] = names
	mu.Unlock()
	if len(names) == 0 {
		return
	}

	columns, err := d.AllColumns(ctx, q, db)
	if err != nil {
		fail(fmt.Sprintf("Failed to load columns for database '%s': %s", db, err))
		return
	}
	constraints, _ := d.AllConstraints(ctx, q, db)

	mu.Lock()
	defer mu.Unlock()
	for table, cols := range columns {
		snap.Columns[db+"."+table] = cols
	}
	for _, name := range names {
		if snap.Columns[db+"."+name] == nil {
			snap.Columns[db+"."+name] = []Column{}
		}
	}
	for table, c := range constraints {
		snap.Constraints[db+"."+table] = c
	}
}
