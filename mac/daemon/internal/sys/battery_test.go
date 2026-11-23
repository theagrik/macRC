package sys

import "testing"

func TestBatteryStatusUsesPowerSource(t *testing.T) {
	for _, tc := range []struct {
		name, source, row, status string
		percent                   float64
	}{
		{"charge limit", "AC Power", "80%; AC attached; not charging present: true", "Plugged In (Not Charging)", 80},
		{"charging", "AC Power", "42%; charging; 1:15 remaining present: true", "Charging", 42},
		{"full", "AC Power", "100%; charged; 0:00 remaining present: true", "AC Charged", 100},
		{"unplugged", "Battery Power", "75%; discharging; 2:00 remaining present: true", "On Battery", 75},
	} {
		t.Run(tc.name, func(t *testing.T) {
			report := "Now drawing from '" + tc.source + "'\n -InternalBattery-0 (id=35520611)\t" + tc.row
			percent, status := batteryStatus(report)
			if percent == nil || *percent != tc.percent || status != tc.status {
				t.Fatalf("batteryStatus(%q) = (%v, %q); want (%g, %q)", report, percent, status, tc.percent, tc.status)
			}
		})
	}

	percent, status := batteryStatus("Now drawing from 'AC Power'\n")
	if percent != nil || status != "Plugged In" {
		t.Fatalf("AC with no battery = (%v, %q)", percent, status)
	}
}
