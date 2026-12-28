//go:build infra

// Package infra checks the resources Terraform would create.
// Run it with "make infra-check", which creates each stack against a mocked
// AWS, saves the result and sets INFRA_RESULTS. It needs no credentials.
package infra

import (
	"bufio"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

var stacks = []string{"shared", "acc", "prod"}

type resource struct {
	Address string         `json:"address"`
	Mode    string         `json:"mode"`
	Type    string         `json:"type"`
	Values  map[string]any `json:"values"`
}

type module struct {
	Resources []resource `json:"resources"`
	Children  []module   `json:"child_modules"`
}

type state struct {
	Root    module `json:"root_module"`
	Schemas map[string]struct {
		Resources map[string]struct {
			Block struct {
				Attributes map[string]json.RawMessage `json:"attributes"`
			} `json:"block"`
		} `json:"resource_schemas"`
	} `json:"provider_schemas"`
}

type stack struct {
	resources []resource
	taggable  map[string]bool
}

func load(t *testing.T, name string) stack {
	t.Helper()
	f, err := os.Open(filepath.Join(os.Getenv("INFRA_RESULTS"), name+".jsonl"))
	if err != nil {
		t.Fatalf("no result for this stack; run make infra-check: %v", err)
	}
	defer f.Close()

	dec := json.NewDecoder(bufio.NewReader(f))
	for dec.More() {
		var msg struct {
			State *state `json:"test_state"`
		}
		if err := dec.Decode(&msg); err != nil {
			t.Fatalf("read terraform output: %v", err)
		}
		if msg.State != nil {
			return newStack(msg.State)
		}
	}
	t.Fatal("terraform did not create this stack; its errors are printed above")
	return stack{}
}

func newStack(s *state) stack {
	out := stack{resources: flatten(s.Root), taggable: map[string]bool{}}
	for _, provider := range s.Schemas {
		for name, schema := range provider.Resources {
			_, out.taggable[name] = schema.Block.Attributes["tags"]
		}
	}
	return out
}

func flatten(m module) []resource {
	all := m.Resources
	for _, child := range m.Children {
		all = append(all, flatten(child)...)
	}
	return all
}

func (s stack) ofType(typ string) []resource {
	var out []resource
	for _, r := range s.resources {
		if r.Type == typ {
			out = append(out, r)
		}
	}
	return out
}

// one returns the only resource of a type.
func (s stack) one(t *testing.T, typ string) resource {
	t.Helper()
	found := s.ofType(typ)
	if len(found) != 1 {
		t.Fatalf("found %d %s, want 1", len(found), typ)
	}
	return found[0]
}

// str returns a text attribute. A missing one reads as empty.
func (r resource) str(key string) string {
	v, _ := r.Values[key].(string)
	return v
}

// block returns the first nested block with this name, or an empty one.
func (r resource) block(key string) resource {
	out := resource{Address: r.Address + "." + key}
	if blocks, _ := r.Values[key].([]any); len(blocks) > 0 {
		out.Values, _ = blocks[0].(map[string]any)
	}
	return out
}

func (r resource) want(t *testing.T, expected map[string]any) {
	t.Helper()
	for key, want := range expected {
		if got := r.Values[key]; got != want {
			t.Errorf("%s: %s = %v, want %v", r.Address, key, got, want)
		}
	}
}

func decode(t *testing.T, text string, into any) {
	t.Helper()
	if err := json.Unmarshal([]byte(text), into); err != nil {
		t.Fatalf("decode %q: %v", text, err)
	}
}

func eachStack(t *testing.T, names []string, check func(t *testing.T, name string, s stack)) {
	t.Helper()
	for _, name := range names {
		t.Run(name, func(t *testing.T) { check(t, name, load(t, name)) })
	}
}
