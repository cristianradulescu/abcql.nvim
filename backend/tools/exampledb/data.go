package main

import (
	"fmt"
	"math/rand/v2"
	"strings"
	"time"
)

// newRand returns the generator's random source. A fixed seed per data set keeps the output
// identical from run to run, so regenerating a committed file produces no diff.
func newRand(seed uint64) *rand.Rand {
	return rand.New(rand.NewPCG(seed, 0x61626371))
}

func pick[T any](r *rand.Rand, items []T) T {
	return items[r.IntN(len(items))]
}

// between returns an integer in [lo, hi].
func between(r *rand.Rand, lo, hi int) int {
	return lo + r.IntN(hi-lo+1)
}

// cents returns an amount in [lo, hi] with two decimals, as a string so DECIMAL columns get the
// exact value.
func cents(r *rand.Rand, lo, hi int) string {
	v := between(r, lo*100, hi*100)
	return fmt.Sprintf("%d.%02d", v/100, v%100)
}

// epoch anchors every generated timestamp, so the data doesn't depend on when it was generated.
var epoch = time.Date(2025, 12, 31, 23, 59, 59, 0, time.UTC)

// timeWithin returns a time up to days before epoch.
func timeWithin(r *rand.Rand, days int) time.Time {
	return epoch.Add(-time.Duration(r.Int64N(int64(days)*24*int64(time.Hour/time.Second))) * time.Second)
}

const dateTimeLayout = "2006-01-02 15:04:05"

var firstNames = []string{
	"Ada", "Alan", "Grace", "Linus", "Margaret", "Dennis", "Barbara", "Ken", "Frances", "Edsger",
	"Radia", "Donald", "Hedy", "Guido", "Katherine", "Bjarne", "Annie", "Niklaus", "Joan", "Tim",
	"Sophie", "Mateo", "Ioana", "Andrei", "Elena", "Lukas", "Chiara", "Yuki", "Priya", "Omar",
	"Zoë", "José", "Björn", "Agnieszka", "Søren", "Renée", "Çağla", "Ngozi", "Mei", "Aarav",
}

var lastNames = []string{
	"Lovelace", "Turing", "Hopper", "Torvalds", "Hamilton", "Ritchie", "Liskov", "Thompson", "Allen",
	"Dijkstra", "Perlman", "Knuth", "Lamarr", "van Rossum", "Johnson", "Stroustrup", "Easley", "Wirth",
	"Clarke", "Berners-Lee", "Popescu", "Ionescu", "Müller", "Rossi", "García", "Tanaka", "Sharma",
	"Haddad", "O'Brien", "Kowalski", "Nørgaard", "Lefèvre", "Yılmaz", "Okafor", "Chen", "Patel",
}

var cities = []struct{ Country, City string }{
	{"RO", "București"}, {"RO", "Cluj-Napoca"}, {"DE", "München"}, {"DE", "Köln"}, {"FR", "Paris"},
	{"FR", "Besançon"}, {"ES", "A Coruña"}, {"IT", "Torino"}, {"PL", "Kraków"}, {"PL", "Łódź"},
	{"CH", "Zürich"}, {"DK", "Århus"}, {"TR", "İstanbul"}, {"BR", "São Paulo"}, {"JP", "東京"},
	{"JP", "大阪"}, {"CN", "北京"}, {"IN", "Bengaluru"}, {"NG", "Lagos"}, {"US", "New York"},
	{"US", "San Francisco"}, {"GB", "London"}, {"IE", "Dublin"}, {"NL", "Den Haag"},
}

var words = strings.Fields(`lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod
tempor incididunt ut labore et dolore magna aliqua enim ad minim veniam quis nostrud exercitation
ullamco laboris nisi aliquip ex ea commodo consequat duis aute irure in reprehenderit voluptate velit
esse cillum fugiat nulla pariatur excepteur sint occaecat cupidatat non proident sunt culpa qui
officia deserunt mollit anim id est laborum`)

// sentence returns n words of filler text, capitalised, with a full stop.
func sentence(r *rand.Rand, n int) string {
	parts := make([]string, n)
	for i := range parts {
		parts[i] = pick(r, words)
	}
	s := strings.Join(parts, " ")
	return strings.ToUpper(s[:1]) + s[1:] + "."
}

// slug lowercases s and joins its words with dashes.
func slug(s string) string {
	return strings.ToLower(strings.Join(strings.Fields(s), "-"))
}

// emailFor builds a unique address from a name and a sequence number.
func emailFor(first, last string, n int) string {
	clean := func(s string) string {
		var b strings.Builder
		for _, c := range strings.ToLower(s) {
			if c >= 'a' && c <= 'z' {
				b.WriteRune(c)
			}
		}
		if b.Len() == 0 {
			return "x"
		}
		return b.String()
	}
	return fmt.Sprintf("%s.%s%d@example.com", clean(first), clean(last), n)
}

// randomBytes returns n bytes from r.
func randomBytes(r *rand.Rand, n int) []byte {
	b := make([]byte, n)
	for i := range b {
		b[i] = byte(r.IntN(256))
	}
	return b
}
