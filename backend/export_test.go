package main

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
)

func TestExportCommand(t *testing.T) {
	var out bytes.Buffer
	code := run([]string{"export"}, strings.NewReader(`{"format":"update","headers":["id","name"],"rows":[["1","O'Brien"],["2",null]],"engine":"mysql","table":"users","key_columns":[0]}`), &out, &out)
	var res struct {
		Lines     []string `json:"lines"`
		Extension string   `json:"extension"`
		Charwise  bool     `json:"charwise"`
	}
	if code != 0 || json.Unmarshal(out.Bytes(), &res) != nil {
		t.Fatalf("exit %d: %s", code, out.String())
	}
	want := []string{"UPDATE `users` SET `name` = 'O''Brien' WHERE `id` = 1;", "UPDATE `users` SET `name` = NULL WHERE `id` = 2;"}
	if strings.Join(res.Lines, "\n") != strings.Join(want, "\n") || res.Extension != "sql" || res.Charwise {
		t.Errorf("got %+v", res)
	}

	out.Reset()
	if code := run([]string{"export"}, strings.NewReader(`{"op":"list"}`), &out, &out); code != 0 ||
		!strings.Contains(out.String(), `{"name":"values","description":"one comma-separated line for IN (...)","extension":"values","charwise":true}`) {
		t.Errorf("list: exit %d: %s", code, out.String())
	}

	out.Reset()
	if code := run([]string{"export"}, strings.NewReader(`{"format":"rows","headers":["v"],"rows":[["NULL"]]}`), &out, &out); code != 1 ||
		strings.TrimSpace(out.String()) != `{"error":"No non-NULL values"}` {
		t.Errorf("error: exit %d: %s", code, out.String())
	}
}
