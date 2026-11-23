package sys

import "testing"

func TestMemoryUsedBytesExcludesCache(t *testing.T) {
	const stats = `Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages active:                                1255986.
Pages inactive:                              1252684.
Pages wired down:                             267249.
Pages purgeable:                               24393.
File-backed pages:                           1041368.
Anonymous pages:                             1470015.
Pages stored in compressor:                   748470.
Pages occupied by compressor:                 283863.
`
	used, ok := memoryUsedBytes(stats)
	if !ok || used != 32714489856 {
		t.Fatalf("used = %.0f bytes, available = %t", used, ok)
	}
	if _, ok := memoryUsedBytes("Mach Virtual Memory Statistics: (page size of 16384 bytes)\nPages wired down: 10.\n"); ok {
		t.Fatal("partial VM output must not produce a memory metric")
	}
}
