package main

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"math"
	"math/rand/v2"
	"os"
	"path/filepath"
	"strings"

	_ "modernc.org/sqlite"
)

// showcaseMaxBytes caps examples/showcase.db: the file is committed, so it must stay small.
const showcaseMaxBytes = 512 * 1024

// showcaseModules are the table-name prefixes of the showcase database and their entities. The
// first module is created first so the others can reference its users; each table of a module
// may reference an earlier one of the same module. 150 tables in all, enough to scroll the tree.
var showcaseModules = []struct {
	Prefix   string
	Entities []string
}{
	{"sys", []string{"users", "roles", "permissions", "role_permissions", "sessions", "audit_events", "settings", "feature_flags", "api_keys", "webhooks", "jobs", "job_runs"}},
	{"acct", []string{"accounts", "journals", "journal_lines", "periods", "fiscal_years", "cost_centers", "tax_codes", "currencies", "exchange_rates", "budgets", "budget_lines", "reconciliations"}},
	{"crm", []string{"companies", "contacts", "leads", "opportunities", "activities", "campaigns", "segments", "notes", "tags", "pipelines", "stages", "quotes"}},
	{"fin", []string{"invoices", "invoice_lines", "payments", "refunds", "credit_notes", "bank_accounts", "bank_statements", "statement_lines", "dunning_levels", "payment_terms", "write_offs", "payouts"}},
	{"hr", []string{"employees", "departments", "positions", "contracts", "leave_requests", "leave_types", "payroll_runs", "payslips", "benefits", "trainings", "reviews", "applicants"}},
	{"inv", []string{"warehouses", "locations", "items", "stock_levels", "stock_moves", "lots", "serials", "adjustments", "counts", "count_lines", "reorder_rules", "units"}},
	{"it", []string{"assets", "licenses", "software", "incidents", "changes", "change_approvals", "service_catalog", "requests", "vendors", "contracts", "sites", "configs"}},
	{"legal", []string{"matters", "contracts", "clauses", "signatures", "documents", "holds"}},
	{"mkt", []string{"emails", "email_sends", "landing_pages", "forms", "form_submissions", "utm_sources", "ab_tests", "ab_variants", "coupons", "coupon_redemptions", "newsletters", "subscribers"}},
	{"prod", []string{"products", "variants", "categories", "attributes", "attribute_values", "bundles", "bundle_items", "price_lists", "prices", "images", "reviews", "suppliers"}},
	{"proj", []string{"projects", "milestones", "tasks", "task_comments", "time_entries", "sprints", "boards", "board_columns", "risks", "issues", "dependencies", "members"}},
	{"ship", []string{"carriers", "shipments", "packages", "tracking_events", "rates", "zones", "manifests", "returns", "return_lines", "labels", "pickups", "customs_docs"}},
	{"sup", []string{"queues", "agents", "tickets", "ticket_messages", "slas", "macros", "surveys", "articles", "article_views", "escalations", "shifts", "tags"}},
}

// showcaseColumn is one optional column of a module table, with how to fill it.
type showcaseColumn struct {
	Def   string
	Value func(r *rand.Rand) any
}

var showcaseExtraColumns = []showcaseColumn{
	{"amount NUMERIC(12,2)", func(r *rand.Rand) any { return cents(r, 0, 9999) }},
	{"quantity INTEGER NOT NULL DEFAULT 0", func(r *rand.Rand) any { return between(r, 0, 500) }},
	{"starts_on DATE", func(r *rand.Rand) any { return timeWithin(r, 900).Format("2006-01-02") }},
	{"is_enabled BOOLEAN NOT NULL DEFAULT 1", func(r *rand.Rand) any { return r.IntN(2) }},
	{"priority INTEGER", func(r *rand.Rand) any { return between(r, 1, 5) }},
	{"description TEXT", func(r *rand.Rand) any { return sentence(r, between(r, 2, 9)) }},
	{"email TEXT", func(r *rand.Rand) any {
		return emailFor(pick(r, firstNames), pick(r, lastNames), between(r, 1, 99))
	}},
}

var showcaseStatuses = []string{"open", "active", "pending", "closed", "archived"}

// showcaseTable is one generated module table.
type showcaseTable struct {
	Name      string
	ParentCol string // the column referencing Parent, "" for none
	Parent    string
	Extras    []showcaseColumn
	Rows      int
}

// singular turns an entity name into the stem of its foreign-key column.
func singular(entity string) string {
	switch {
	case strings.HasSuffix(entity, "ies"):
		return strings.TrimSuffix(entity, "ies") + "y"
	case strings.HasSuffix(entity, "s"):
		return strings.TrimSuffix(entity, "s")
	}
	return entity
}

// showcaseTables lays out the module tables. Everything is drawn from a fixed seed.
func showcaseTables() []showcaseTable {
	r := newRand(1)
	var tables []showcaseTable
	for _, m := range showcaseModules {
		for j, entity := range m.Entities {
			t := showcaseTable{Name: m.Prefix + "_" + entity}
			if j > 0 {
				parent := m.Entities[r.IntN(j)]
				t.Parent = m.Prefix + "_" + parent
				t.ParentCol = singular(parent) + "_id"
			}
			for _, i := range r.Perm(len(showcaseExtraColumns))[:r.IntN(3)] {
				t.Extras = append(t.Extras, showcaseExtraColumns[i])
			}
			switch {
			case t.Name == "sys_users":
				t.Rows = 8
			case r.IntN(7) == 0:
				t.Rows = 0 // a few empty tables
			default:
				t.Rows = between(r, 1, 5)
			}
			tables = append(tables, t)
		}
	}
	return tables
}

func (t showcaseTable) createSQL() string {
	cols := []string{"id INTEGER PRIMARY KEY", "code TEXT NOT NULL", "name TEXT NOT NULL"}
	if t.ParentCol != "" {
		cols = append(cols, fmt.Sprintf("%s INTEGER REFERENCES %s(id)", t.ParentCol, t.Parent))
	}
	cols = append(cols, "status TEXT NOT NULL")
	for _, c := range t.Extras {
		cols = append(cols, c.Def)
	}
	cols = append(cols, "created_by INTEGER REFERENCES sys_users(id)", "created_at DATETIME NOT NULL")
	return fmt.Sprintf("CREATE TABLE %s (\n  %s\n)", t.Name, strings.Join(cols, ",\n  "))
}

// wideColumns is the one wide table: 30 columns of every shape a result cell can take.
var wideColumns = []string{
	"id INTEGER PRIMARY KEY",
	"uuid TEXT NOT NULL",
	"short_code TEXT",
	"first_name TEXT NOT NULL",
	"last_name TEXT NOT NULL",
	"email TEXT",
	`"Display Name" TEXT`,
	`"order" INTEGER`,
	`"MixedCase" TEXT`,
	"is_active BOOLEAN NOT NULL",
	"quantity INTEGER",
	"price NUMERIC(10,2)",
	"ratio REAL",
	"created_at DATETIME NOT NULL",
	"birth_date DATE",
	"wakeup_time TIME",
	"country_code TEXT",
	"city TEXT",
	"notes TEXT",
	"multiline TEXT",
	"padded TEXT",
	"emoji TEXT",
	"json_payload JSON",
	"avatar BLOB",
	"nullable_text TEXT",
	"always_null TEXT",
	"ip_address TEXT",
	"homepage_url TEXT",
	"a_rather_long_column_name_to_check_header_widths INTEGER",
	"owner_id INTEGER REFERENCES sys_users(id)",
}

const wideRows = 200

var emojis = []string{"🙂", "🚀", "🐘🐬", "✅", "⚠️", "👍🏽", "🇷🇴", "👩‍💻", "🎉🎉🎉", "∑ ≠ ∞"}

// wideRow returns the values of row id of the wide table.
func wideRow(r *rand.Rand, id int) []any {
	first, last := pick(r, firstNames), pick(r, lastNames)
	place := pick(r, cities)
	display := first + " " + last
	if r.IntN(5) == 0 {
		display = "Dr. " + display
	}
	short := strings.Repeat(string(rune('A'+r.IntN(26))), between(r, 1, 3))
	quantity := between(r, -500, 5000)
	if r.IntN(10) == 0 {
		quantity = between(r, 1_000_000, 2_000_000_000)
	}
	ratio := r.Float64() * math.Pow(10, float64(between(r, -6, 6)))
	notes := sentence(r, between(r, 3, 12))
	if r.IntN(4) == 0 {
		notes = sentence(r, between(r, 25, 45)) // wider than ui.cell_max_width
	}
	multiline := fmt.Sprintf("line one of %d\nline two\tafter a tab", id)
	padded := fmt.Sprintf("%*s%s%*s", between(r, 1, 4), "", pick(r, words), between(r, 0, 4), "")
	payload, _ := json.Marshal(map[string]any{
		"id":     id,
		"tags":   []string{pick(r, words), pick(r, words)},
		"nested": map[string]any{"ok": r.IntN(2) == 0, "score": between(r, 0, 100)},
	})
	var avatar any
	if r.IntN(3) > 0 {
		avatar = randomBytes(r, between(r, 4, 16))
	}
	// SQL NULL, the text 'NULL', an empty string, lowercase 'null' and a plain value, in turn.
	var nullable any
	switch id % 5 {
	case 0:
		nullable = nil
	case 1:
		nullable = "NULL"
	case 2:
		nullable = ""
	case 3:
		nullable = "null"
	default:
		nullable = pick(r, words)
	}
	ip := fmt.Sprintf("10.%d.%d.%d", r.IntN(256), r.IntN(256), between(r, 1, 254))
	if r.IntN(4) == 0 {
		ip = fmt.Sprintf("2001:db8::%x:%x", r.IntN(0x10000), r.IntN(0x10000))
	}
	url := fmt.Sprintf("https://www.example.com/%s/%s?utm_source=%s&ref=%d", slug(place.City), strings.Repeat(pick(r, words)+"/", between(r, 1, 6)), pick(r, words), id)
	var email any = emailFor(first, last, id)
	if r.IntN(8) == 0 {
		email = nil
	}
	return []any{
		id,
		fmt.Sprintf("%x-%x-%x-%x-%x", randomBytes(r, 4), randomBytes(r, 2), randomBytes(r, 2), randomBytes(r, 2), randomBytes(r, 6)),
		short,
		first,
		last,
		email,
		display,
		between(r, 1, wideRows),
		pick(r, words),
		r.IntN(2),
		quantity,
		cents(r, 0, 2500),
		ratio,
		timeWithin(r, 730).Format(dateTimeLayout),
		timeWithin(r, 365*60).AddDate(-18, 0, 0).Format("2006-01-02"),
		fmt.Sprintf("%02d:%02d:00", between(r, 5, 9), r.IntN(60)),
		place.Country,
		place.City,
		notes,
		multiline,
		padded,
		pick(r, emojis),
		string(payload),
		avatar,
		nullable,
		nil,
		ip,
		url,
		between(r, 0, 9),
		between(r, 1, 8),
	}
}

// showcaseViews are a few views, so the tree shows both kinds of relation.
var showcaseViews = []string{
	`CREATE VIEW v_wide_active AS
  SELECT id, first_name, last_name, email, city FROM wide_everything WHERE is_active = 1`,
	`CREATE VIEW v_fin_open_invoices AS
  SELECT id, code, name, created_at FROM fin_invoices WHERE status = 'open'`,
	`CREATE VIEW v_sys_user_tickets AS
  SELECT u.id, u.name, COUNT(t.id) AS tickets
  FROM sys_users u LEFT JOIN sup_tickets t ON t.created_by = u.id
  GROUP BY u.id, u.name`,
	`CREATE VIEW v_proj_open_tasks AS
  SELECT id, code, name, status FROM proj_tasks WHERE status IN ('open', 'pending')`,
}

// showcaseIndexes give `K` on a table something to show besides the primary key.
var showcaseIndexes = []string{
	"CREATE UNIQUE INDEX wide_everything_uuid ON wide_everything (uuid)",
	"CREATE INDEX wide_everything_name ON wide_everything (last_name, first_name)",
	"CREATE UNIQUE INDEX sys_users_code ON sys_users (code)",
	"CREATE INDEX fin_invoices_status ON fin_invoices (status, created_at)",
}

// writeShowcase builds the showcase database at path (replacing it) and returns its size. The
// file is built next to path and renamed into place, so a failed run leaves the old one.
func writeShowcase(path string, maxBytes int64) (int64, error) {
	tmp := filepath.Join(filepath.Dir(path), "."+filepath.Base(path)+".tmp")
	os.Remove(tmp)
	defer os.Remove(tmp)

	// A 1 KiB page keeps the many nearly empty tables (one page each) small.
	db, err := sql.Open("sqlite", tmp+"?_pragma=page_size(1024)&_pragma=journal_mode(DELETE)")
	if err != nil {
		return 0, err
	}
	defer db.Close()
	db.SetMaxOpenConns(1)

	if err := fillShowcase(db); err != nil {
		return 0, err
	}
	if _, err := db.Exec("VACUUM"); err != nil {
		return 0, err
	}
	if err := db.Close(); err != nil {
		return 0, err
	}
	info, err := os.Stat(tmp)
	if err != nil {
		return 0, err
	}
	if info.Size() > maxBytes {
		return 0, fmt.Errorf("%s would be %d KiB, over the %d KiB limit", path, info.Size()/1024, maxBytes/1024)
	}
	return info.Size(), os.Rename(tmp, path)
}

func fillShowcase(db *sql.DB) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()

	r := newRand(2)
	rows := map[string]int{}
	for _, t := range showcaseTables() {
		if _, err := tx.Exec(t.createSQL()); err != nil {
			return fmt.Errorf("%s: %w", t.Name, err)
		}
		for id := 1; id <= t.Rows; id++ {
			cols := []string{"id", "code", "name"}
			vals := []any{id, fmt.Sprintf("%s-%03d", strings.ToUpper(strings.SplitN(t.Name, "_", 2)[0]), id), strings.TrimSuffix(sentence(r, between(r, 1, 3)), ".")}
			if t.ParentCol != "" {
				cols = append(cols, t.ParentCol)
				if n := rows[t.Parent]; n > 0 {
					vals = append(vals, between(r, 1, n))
				} else {
					vals = append(vals, nil)
				}
			}
			cols = append(cols, "status")
			vals = append(vals, pick(r, showcaseStatuses))
			for _, c := range t.Extras {
				cols = append(cols, strings.Fields(c.Def)[0])
				vals = append(vals, c.Value(r))
			}
			cols = append(cols, "created_by", "created_at")
			vals = append(vals, between(r, 1, 8), timeWithin(r, 365).Format(dateTimeLayout))
			if err := insertRow(tx, t.Name, cols, vals); err != nil {
				return err
			}
		}
		rows[t.Name] = t.Rows
	}

	create := "CREATE TABLE wide_everything (\n  " + strings.Join(wideColumns, ",\n  ") + "\n)"
	if _, err := tx.Exec(create); err != nil {
		return fmt.Errorf("wide_everything: %w", err)
	}
	cols := make([]string, len(wideColumns))
	for i, def := range wideColumns {
		cols[i] = strings.Fields(def)[0]
		if strings.HasPrefix(def, `"`) {
			cols[i] = def[:strings.Index(def[1:], `"`)+2]
		}
	}
	for id := 1; id <= wideRows; id++ {
		if err := insertRow(tx, "wide_everything", cols, wideRow(r, id)); err != nil {
			return err
		}
	}

	for _, stmt := range append(showcaseIndexes, showcaseViews...) {
		if _, err := tx.Exec(stmt); err != nil {
			return fmt.Errorf("%s: %w", stmt, err)
		}
	}
	return tx.Commit()
}

func insertRow(tx *sql.Tx, table string, cols []string, vals []any) error {
	marks := strings.TrimSuffix(strings.Repeat("?, ", len(vals)), ", ")
	q := fmt.Sprintf("INSERT INTO %s (%s) VALUES (%s)", table, strings.Join(cols, ", "), marks)
	if _, err := tx.Exec(q, vals...); err != nil {
		return fmt.Errorf("%s: %w", table, err)
	}
	return nil
}
