package processes

import "testing"

func TestOwnershipAndProtectedProcesses(t *testing.T) {
	fixtures := []Process{{PID: 1, UID: 501}, {PID: 100, UID: 501}, {PID: 99, UID: 501}, {PID: 200, UID: 0}, {PID: 201, UID: 501, Name: "/Applications/macRC.app/Contents/MacOS/macRCMenu"}}
	for _, p := range fixtures {
		if canTerminate(p, 501, 100, 99) == nil {
			t.Fatalf("protected/foreign PID %d allowed", p.PID)
		}
	}
	if e := canTerminate(Process{PID: 250, UID: 501, Name: "fixture"}, 501, 100, 99); e != nil {
		t.Fatal(e)
	}
}
func TestProcessFixtureParsing(t *testing.T) {
	p := Parse(" 250 501 demo 12.5 2048 /Applications/Example App.app/Contents/MacOS/Example App\ninvalid\n")
	if len(p) != 1 || p[0].Memory != 2 || p[0].CPU != 12.5 || p[0].Name != "/Applications/Example App.app/Contents/MacOS/Example App" {
		t.Fatalf("invalid process parse %+v", p)
	}
}
