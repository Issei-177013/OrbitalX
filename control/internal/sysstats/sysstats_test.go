package sysstats

import "testing"

func TestCollect(t *testing.T) {
	s := Collect()
	if s == nil {
		t.Fatal("expected non-nil stats")
	}
	if s.NumCPU < 1 {
		t.Fatalf("expected NumCPU >= 1, got %d", s.NumCPU)
	}
	if s.CPUPercent < 0 || s.CPUPercent > 100 {
		t.Fatalf("CPUPercent out of range: %f", s.CPUPercent)
	}
}
