package sqltext

import "testing"

func TestIsWrite(t *testing.T) {
	reads := []string{
		"select 1",
		"SHOW TABLES",
		"describe t",
		"explain select 1",
		"with x as (select 1) select * from x",
		"(select 1)",
		"-- delete\nselect 1",
		"",
		"-- only a comment",
	}
	writes := []string{
		"insert into t values (1)",
		"UPDATE t set x=1",
		"delete from t",
		"drop table t",
		"alter table t add c int",
		"truncate t",
		"create table t (x int)",
		"set foreign_key_checks=0",
		"-- note\n/* more */ delete from t",
	}
	for _, sql := range reads {
		if IsWrite(sql) {
			t.Errorf("IsWrite(%q) = true, want false", sql)
		}
	}
	for _, sql := range writes {
		if !IsWrite(sql) {
			t.Errorf("IsWrite(%q) = false, want true", sql)
		}
	}
}

func TestFirstKeyword(t *testing.T) {
	cases := map[string]string{
		"select 1":         "SELECT",
		"  ( ( select 1))": "",
		"(( select 1))":    "SELECT",
		"-- c\nUpdate t":   "UPDATE",
		"1":                "",
		"":                 "",
		"/* c */ start_x":  "START_X",
		"select_1 from":    "SELECT_",
	}
	for sql, want := range cases {
		if got := FirstKeyword(sql); got != want {
			t.Errorf("FirstKeyword(%q) = %q, want %q", sql, got, want)
		}
	}
}

func TestIsExec(t *testing.T) {
	cases := map[string]bool{
		"INSERT INTO users VALUES (1)":     true,
		"update users set x = 1":           true,
		"  DELETE FROM users WHERE 1=1":    true,
		"REPLACE INTO users VALUES (1)":    true,
		"-- fix\nUPDATE users SET x = 1":   true,
		"/* c */ delete from users":        true,
		"SELECT * FROM users":              false,
		"SHOW TABLES":                      false,
		"DESCRIBE users":                   false,
		"WITH c AS (SELECT 1) DELETE FROM": false,
		"":                                 false,
	}
	for sql, want := range cases {
		if got := IsExec(sql); got != want {
			t.Errorf("IsExec(%q) = %v, want %v", sql, got, want)
		}
	}
}

func TestSchemaChange(t *testing.T) {
	cases := map[string]bool{
		"create table t (a int)": true,
		"-- c\nALTER TABLE t":    true,
		"drop view v":            true,
		"RENAME TABLE a TO b":    true,
		"truncate t":             false,
		"select 1":               false,
	}
	for sql, want := range cases {
		if got := SchemaChange(sql); got != want {
			t.Errorf("SchemaChange(%q) = %v, want %v", sql, got, want)
		}
	}
}

func TestImplicitCommit(t *testing.T) {
	commits := map[string]string{
		"BEGIN":                       "BEGIN",
		"-- c\nstart transaction":     "START",
		"drop table t":                "DROP",
		"ALTER TABLE t ADD c int":     "ALTER",
		"truncate t":                  "TRUNCATE",
		"LOCK TABLES t WRITE":         "LOCK",
		"grant select on *.* to u":    "GRANT",
		"SET autocommit = 1":          "SET autocommit = 1",
		"set @@session.autocommit=ON": "SET autocommit = 1",
	}
	for sql, want := range commits {
		if got := ImplicitCommit(sql); got != want {
			t.Errorf("ImplicitCommit(%q) = %q, want %q", sql, got, want)
		}
	}
	for _, sql := range []string{
		"SELECT 1",
		"UPDATE t SET a = 1",
		"CREATE TEMPORARY TABLE t (a int)",
		"DROP TEMPORARY TABLE t",
		"SET autocommit = 0",
		"SET @a = 1",
		"COMMIT",
		"",
	} {
		if got := ImplicitCommit(sql); got != "" {
			t.Errorf("ImplicitCommit(%q) = %q, want none", sql, got)
		}
	}
}
