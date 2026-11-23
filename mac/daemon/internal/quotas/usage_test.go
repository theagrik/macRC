package quotas

import (
	"testing"
	"time"
)

func TestUsageKeepsModelBudgetsSeparate(t *testing.T) {
	now := time.Date(2026, 11, 11, 0, 0, 0, 0, time.UTC)
	raw := "\x1b[32mGEMINI MODELS\x1b[0m\r\nWeekly Limit Remaining\n[████] 100.00%\nQuota available\nFive Hour Limit Remaining\n[████] 80.00%\nRefreshes in 2h 30m\nCLAUDE AND GPT MODELS\nWeekly Limit Remaining\n[████] 60.00%\nFive Hour Limit Remaining\n[████] 40.00%\nGEMINI 4 ARGON\nGemini 4 Argon Weekly Limit\n[████] 99.84%\nRefreshes in 161h 8m"
	q := ParseUsage(raw, now)
	if !q.Available || len(q.Groups) != 3 || q.FiveHour.Remaining != 80 || q.Weekly.Remaining != 100 {
		t.Fatalf("wrong summary: %+v", q)
	}
	if q.Groups[1].FiveHour.Remaining != 40 || q.Groups[2].FiveHour != nil || q.Groups[2].Weekly.Remaining != 99.84 {
		t.Fatalf("budgets mixed: %+v", q.Groups)
	}
	if q.Weekly.ResetsAt != nil || !q.FiveHour.ResetEstimated || q.FiveHour.ResetsAt.Sub(now) != 150*time.Minute {
		t.Fatal("invented or incorrect reset")
	}
	if q.Groups[2].Weekly.ResetsAt.Sub(now) != (161*time.Hour + 8*time.Minute) {
		t.Fatal("Argon reset lost")
	}
}
func TestUsageRejectsUnlabeledOrInvalidPercent(t *testing.T) {
	for _, raw := range []string{"Remaining AI Credits: not enabled", "GEMINI MODELS\n100%", "GEMINI MODELS\nWeekly Limit Remaining\n101%", "UNKNOWN MODELS\nWeekly Limit Remaining\n80%", "GEMINI MODELS\nWeekly Limit Remaining\n-10%"} {
		if ParseUsage(raw, time.Now()).Available {
			t.Fatalf("fabricated budget for %q", raw)
		}
	}
}

func TestUsageUnknownGroupCannotOverwriteKnownBudget(t *testing.T) {
	raw := "GEMINI MODELS\nWeekly Limit Remaining\n80%\nNEW MODEL GROUP\nWeekly Limit Remaining\n10%\nRefreshes in 1h 2m\nCLAUDE AND GPT MODELS\nFive Hour Limit Remaining\n60%"
	q := ParseUsage(raw, time.Now())
	if len(q.Groups) != 2 || q.Weekly == nil || q.Weekly.Remaining != 80 || q.Weekly.ResetsAt != nil || q.Groups[1].FiveHour.Remaining != 60 {
		t.Fatalf("unknown group corrupted known budgets: %+v", q)
	}
}
