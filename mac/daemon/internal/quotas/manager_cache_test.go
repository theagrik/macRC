package quotas

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func managerFixture(t *testing.T, now time.Time) (string, map[string]any) {
	t.Helper()
	root := t.TempDir()
	os.Mkdir(filepath.Join(root, "accounts"), 0700)
	os.WriteFile(filepath.Join(root, "accounts.json"), []byte(`{"current_target_ide":"agy","current_account_id":"test-account"}`), 0600)
	quota := map[string]any{"last_updated": now.Unix(), "quota_groups": []any{
		map[string]any{"display_name": "Gemini Models", "buckets": []any{
			map[string]any{"window": "5h", "remaining_fraction": 0.6, "reset_time": now.Add(time.Hour).Format(time.RFC3339)},
			map[string]any{"window": "weekly", "remaining_fraction": 0.8, "reset_time": now.Add(24 * time.Hour).Format(time.RFC3339)},
		}},
		map[string]any{"display_name": "Claude and GPT Models", "buckets": []any{map[string]any{"window": "5h", "remaining_fraction": 0.1}}},
	}}
	return root, quota
}
func writeManagerFixture(t *testing.T, root string, quota map[string]any) {
	t.Helper()
	b, e := json.Marshal(map[string]any{"token": map[string]any{"refresh_token": "credential-must-not-escape"}, "quota": quota})
	if e != nil {
		t.Fatal(e)
	}
	if e = os.WriteFile(filepath.Join(root, "accounts", "test-account.json"), b, 0600); e != nil {
		t.Fatal(e)
	}
}
func TestManagerCachePreservesBucketsWithoutImportingCredentials(t *testing.T) {
	now := time.Now().UTC()
	root, raw := managerFixture(t, now)
	writeManagerFixture(t, root, raw)
	q, e := ReadManagerCache(root, now)
	if e != nil || !q.Available || len(q.Groups) != 2 || q.FiveHour.Remaining != 60 || q.Weekly.Remaining != 80 || q.Groups[1].FiveHour.Remaining != 10 {
		t.Fatalf("invalid buckets: %+v %v", q, e)
	}
	encoded, _ := json.Marshal(q)
	if strings.Contains(string(encoded), "credential-must-not-escape") || strings.Contains(string(encoded), "refresh_token") {
		t.Fatal("credential escaped quota projection")
	}
	if q.UpdatedAt.Unix() != now.Unix() || q.FiveHour.ResetsAt == nil || q.FiveHour.ResetEstimated {
		t.Fatal("lost provider observation/reset precision")
	}
}
func TestManagerCacheRejectsStaleForbiddenAndUnknownWindows(t *testing.T) {
	now := time.Now().UTC()
	for _, kind := range []string{"stale", "forbidden", "expired", "observed-stale", "unknown", "missing-fraction"} {
		t.Run(kind, func(t *testing.T) {
			root, raw := managerFixture(t, now)
			raw["quota_groups"] = []any{map[string]any{"display_name": "Gemini Models", "buckets": []any{map[string]any{"window": "5h", "remaining_fraction": 0.5}}}}
			b := raw["quota_groups"].([]any)[0].(map[string]any)["buckets"].([]any)[0].(map[string]any)
			switch kind {
			case "stale":
				raw["last_updated"] = now.Add(-11 * time.Minute).Unix()
			case "forbidden":
				raw["is_forbidden"] = true
			case "expired":
				b["reset_time"] = now.Add(-time.Minute).Format(time.RFC3339)
			case "observed-stale":
				b["observed_at"] = now.Add(-11 * time.Minute).UnixMilli()
			case "unknown":
				b["window"] = "daily"
			case "missing-fraction":
				delete(b, "remaining_fraction")
			}
			writeManagerFixture(t, root, raw)
			q, e := ReadManagerCache(root, now)
			if e != nil || q.Available || q.Error == "" {
				t.Fatalf("invalid cache accepted: %+v %v", q, e)
			}
		})
	}
}
func TestManagerCacheRejectsAccountTraversalAndWrongTarget(t *testing.T) {
	for _, index := range []string{`{"current_target_ide":"agy","current_account_id":"../escape"}`, `{"current_target_ide":"classic","current_account_id":"test-account"}`} {
		root := t.TempDir()
		os.WriteFile(filepath.Join(root, "accounts.json"), []byte(index), 0600)
		if _, e := ReadManagerCache(root, time.Now()); e == nil {
			t.Fatal("unselected or unsafe account accepted")
		}
	}
}
