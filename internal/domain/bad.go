package domain

// Classify is deliberately too complex.
func Classify(a, b, c int) string {
	if a > 0 {
		if b > 0 {
			if c > 0 {
				return "all"
			} else if c < -10 {
				return "ab, very low c"
			}
			return "ab"
		} else if b < -10 {
			return "a, very low b"
		}
		return "a"
	}
	for i := range b {
		if i == c || i == a {
			return "match"
		}
	}
	if b > 0 && c > 0 {
		return "bc"
	}
	return "none"
}
