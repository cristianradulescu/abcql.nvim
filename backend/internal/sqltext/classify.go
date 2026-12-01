package sqltext

import "regexp"

// readKeywords start a statement that only reads data. Anything else is a
// write for confirmation and readonly purposes.
var readKeywords = setOf("SELECT", "SHOW", "DESCRIBE", "DESC", "EXPLAIN", "WITH", "USE", "HELP",
	"VALUES", "TABLE", "CHECKSUM", "ANALYZE")

// implicitCommitKeywords make MySQL commit the open transaction before they
// run: DDL, account statements, BEGIN/START TRANSACTION, LOCK/UNLOCK TABLES.
var implicitCommitKeywords = setOf("BEGIN", "START", "CREATE", "ALTER", "DROP", "RENAME", "TRUNCATE",
	"LOCK", "UNLOCK", "GRANT", "REVOKE")

// schemaKeywords start a statement that changes the schema.
var schemaKeywords = setOf("CREATE", "ALTER", "DROP", "RENAME")

// execKeywords start a statement the backend runs with Exec (it reports
// affected rows) rather than Query.
var execKeywords = setOf("INSERT", "UPDATE", "DELETE", "REPLACE")

func setOf(words ...string) map[string]bool {
	set := make(map[string]bool, len(words))
	for _, w := range words {
		set[w] = true
	}
	return set
}

// FirstKeyword returns a statement's first keyword, uppercased, skipping
// leading comments and opening parentheses; "" when there is none.
func FirstKeyword(sql string) string {
	s := StripLeadingComments(sql)
	i := 0
	for i < len(s) && s[i] == '(' {
		i++
	}
	for i < len(s) && isSpace(s[i]) {
		i++
	}
	start := i
	for i < len(s) && (isAlpha(s[i]) || s[i] == '_') {
		i++
	}
	return upper(s[start:i])
}

// IsWrite reports whether a statement may modify data or schema: anything
// whose first keyword isn't a plain read (SELECT, SHOW, DESCRIBE, ...).
func IsWrite(sql string) bool {
	keyword := FirstKeyword(sql)
	return keyword != "" && !readKeywords[keyword]
}

// IsExec reports whether the backend should run a statement with Exec:
// INSERT, UPDATE, DELETE or REPLACE.
func IsExec(sql string) bool {
	return execKeywords[FirstKeyword(sql)]
}

// SchemaChange reports whether a statement is CREATE, ALTER, DROP or RENAME.
func SchemaChange(sql string) bool {
	return schemaKeywords[FirstKeyword(sql)]
}

var (
	setAutocommitRe = regexp.MustCompile(`^set[ \t\n\v\f\r]+[@a-z0-9_.]*autocommit[ \t\n\v\f\r]*=[ \t\n\v\f\r]*([a-z0-9]+)`)
	temporaryRe     = regexp.MustCompile(`^[a-z]+[ \t\n\v\f\r]+temporary[ \t\n\v\f\r]`)
)

// ImplicitCommit returns the keyword by which a statement implicitly commits
// an open transaction ("" when it doesn't): its first keyword when that is a
// DDL/account/transaction/lock keyword (but not CREATE/DROP TEMPORARY TABLE),
// or "SET autocommit = 1".
func ImplicitCommit(sql string) string {
	keyword := FirstKeyword(sql)
	if keyword == "" {
		return ""
	}
	rest := lower(StripLeadingComments(sql))
	if keyword == "SET" {
		m := setAutocommitRe.FindStringSubmatch(rest)
		if m != nil && (m[1] == "1" || m[1] == "on" || m[1] == "true") {
			return "SET autocommit = 1"
		}
		return ""
	}
	if (keyword == "CREATE" || keyword == "DROP") && temporaryRe.MatchString(rest) {
		return ""
	}
	if implicitCommitKeywords[keyword] {
		return keyword
	}
	return ""
}
