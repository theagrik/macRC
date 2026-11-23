package quotas

import (
	"encoding/json"
	"errors"
	"io"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

var managerAccountID = regexp.MustCompile(`^[A-Za-z0-9_-]{1,128}$`)

// ReadManagerCache reads only quota fields for Manager's explicitly selected AGY
// account. It never imports, persists or uses Manager's OAuth credentials.
func ReadManagerCache(root string, now time.Time) (Quota, error) {
	q := Quota{Provider: "antigravity", Source: "Antigravity Manager active AGY account cache"}
	read := func(path string, destination any) error {
		f, e := os.Open(path)
		if e != nil {
			return e
		}
		defer f.Close()
		data, e := io.ReadAll(io.LimitReader(f, (4<<20)+1))
		if e != nil {
			return e
		}
		if len(data) > 4<<20 {
			return errors.New("Manager cache exceeds size limit")
		}
		return json.Unmarshal(data, destination)
	}
	var index struct {
		Current string `json:"current_account_id"`
		AGY     string `json:"current_agy_account_id"`
		Target  string `json:"current_target_ide"`
	}
	if e := read(filepath.Join(root, "accounts.json"), &index); e != nil {
		return q, e
	}
	id := index.AGY
	if id == "" && index.Target == "agy" {
		id = index.Current
	}
	if !managerAccountID.MatchString(id) {
		return q, errors.New("Manager has no selected AGY account")
	}
	type bucket struct {
		ID        string   `json:"bucket_id"`
		Window    string   `json:"window"`
		Remaining *float64 `json:"remaining_fraction"`
		Reset     string   `json:"reset_time"`
		Observed  *int64   `json:"observed_at"`
	}
	var account struct {
		Quota *struct {
			Updated   int64 `json:"last_updated"`
			Forbidden bool  `json:"is_forbidden"`
			Groups    []struct {
				Name    string   `json:"display_name"`
				Buckets []bucket `json:"buckets"`
			} `json:"quota_groups"`
		} `json:"quota"`
	}
	if e := read(filepath.Join(root, "accounts", id+".json"), &account); e != nil {
		return q, e
	}
	if account.Quota == nil {
		return q, errors.New("Manager has no cached quota observation")
	}
	cache := account.Quota
	q.UpdatedAt = time.Unix(cache.Updated, 0).UTC()
	if cache.Forbidden {
		q.Error = "Manager reports this AGY account is unavailable"
		return q, nil
	}
	if cache.Updated <= 0 || q.UpdatedAt.After(now.Add(time.Minute)) || now.Sub(q.UpdatedAt) > 10*time.Minute {
		q.Error = "Manager quota cache is stale; refresh the account in Antigravity Manager"
		return q, nil
	}
	for _, raw := range cache.Groups {
		group := QuotaGroup{Name: strings.TrimSpace(raw.Name)}
		if group.Name == "" {
			continue
		}
		for _, b := range raw.Buckets {
			if b.Remaining == nil || math.IsNaN(*b.Remaining) || *b.Remaining < 0 || *b.Remaining > 1 {
				continue
			}
			observed := q.UpdatedAt
			if b.Observed != nil {
				observed = time.UnixMilli(*b.Observed)
			}
			if observed.After(now.Add(time.Minute)) || now.Sub(observed) > 10*time.Minute {
				continue
			}
			w := &Window{Remaining: *b.Remaining * 100, Used: (1 - *b.Remaining) * 100}
			if b.Reset != "" {
				reset, e := time.Parse(time.RFC3339Nano, b.Reset)
				if e != nil || !reset.After(now) {
					continue
				}
				w.ResetsAt = &reset
			}
			window := strings.ToLower(strings.TrimSpace(b.Window))
			if window == "" {
				if strings.HasSuffix(b.ID, "-5h") {
					window = "5h"
				}
				if strings.HasSuffix(b.ID, "-weekly") {
					window = "weekly"
				}
			}
			switch window {
			case "5h", "5-hour", "five-hour":
				group.FiveHour = w
			case "weekly", "week", "7d":
				group.Weekly = w
			}
		}
		if group.FiveHour == nil && group.Weekly == nil {
			continue
		}
		q.Groups = append(q.Groups, group)
		name := strings.ToLower(group.Name)
		if strings.Contains(name, "gemini") && !strings.Contains(name, "argon") {
			q.FiveHour, q.Weekly = group.FiveHour, group.Weekly
		}
	}
	q.Available = len(q.Groups) > 0
	if !q.Available {
		q.Error = "Manager has no fresh, recognized five-hour or weekly buckets; refresh its AGY account"
	}
	return q, nil
}
