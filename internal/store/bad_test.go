package store

import (
	"sync"
	"testing"
)

func TestDeliberateRace(t *testing.T) {
	var wg sync.WaitGroup
	count := 0
	for range 100 {
		wg.Go(func() { count++ }) // Unsynchronised write.
	}
	wg.Wait()
	t.Logf("count = %d", count)
}
