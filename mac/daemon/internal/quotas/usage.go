package quotas

import (
	"regexp"
	"strconv"
	"strings"
	"time"
)

var usagePercent = regexp.MustCompile(`^\s*(?:\[[^\]]*\]\s*)?(\d+(?:\.\d+)?)\s*%\s*$`)
var usageHeading = regexp.MustCompile(`^[A-Z][A-Z0-9 &-]{2,}$`)
var usageRelative = regexp.MustCompile(`(?i)(?:refreshes|resets?)\s+in\s+(?:(\d+)h\s*)?(?:(\d+)m)?`)

// ParseUsage reads the native /usage screen. Each group's budgets stay separate;
// the legacy top-level windows summarize Gemini models for existing widgets.
// Relative reset labels are minute-resolution estimates, never exact timestamps.
func ParseUsage(raw string, now time.Time) Quota {
	q := Quota{Provider: "antigravity", Source: "pty /usage · Gemini models summary", UpdatedAt: now}
	clean := strings.ReplaceAll(ansi.ReplaceAllString(raw, ""), "\r", "\n")
	groups := map[string]*QuotaGroup{}
	order := []string{}
	var group *QuotaGroup
	var window *Window
	pending := ""
	for _, line := range strings.Split(clean, "\n") {
		line = strings.TrimSpace(line)
		name := ""
		switch line {
		case "GEMINI MODELS":
			name = "Gemini models"
		case "CLAUDE AND GPT MODELS":
			name = "Claude and GPT models"
		case "GEMINI 4 ARGON":
			name = "Gemini 4 Argon"
		}
		if name != "" {
			if groups[name] == nil {
				groups[name] = &QuotaGroup{Name: name}
				order = append(order, name)
			}
			group, window, pending = groups[name], nil, ""
			continue
		}
		// Future model groups must not overwrite the preceding known budget.
		if usageHeading.MatchString(line) {
			group, window, pending = nil, nil, ""
			continue
		}
		if group == nil {
			continue
		}
		switch strings.ToLower(line) {
		case "weekly limit remaining", "gemini 4 argon weekly limit":
			pending, window = "weekly", nil
		case "five hour limit remaining":
			pending, window = "five_hour", nil
		default:
			// Only an explicit known window label can authorize the next percent.
			if pending != "" {
				if p := usagePercent.FindStringSubmatch(line); len(p) > 0 {
					n, err := strconv.ParseFloat(p[1], 64)
					if err == nil && n >= 0 && n <= 100 {
						window = &Window{Remaining: n, Used: 100 - n}
						if pending == "weekly" {
							group.Weekly = window
						} else {
							group.FiveHour = window
						}
					}
					pending = ""
				}
			}
			if window != nil {
				if stamp, err := time.Parse(time.RFC3339, reset.FindString(line)); err == nil {
					window.ResetsAt, window.ResetEstimated = &stamp, false
				} else if m := usageRelative.FindStringSubmatch(line); len(m) > 0 && (m[1] != "" || m[2] != "") {
					h, _ := strconv.ParseInt(m[1], 10, 64)
					minutes, _ := strconv.ParseInt(m[2], 10, 64)
					if h <= 24*366 && minutes <= 59 {
						stamp := now.Add(time.Duration(h*60+minutes) * time.Minute)
						window.ResetsAt, window.ResetEstimated = &stamp, true
					}
				}
			}
		}
	}
	for _, name := range order {
		g := groups[name]
		if g.FiveHour != nil || g.Weekly != nil {
			q.Groups = append(q.Groups, *g)
		}
	}
	if g := groups["Gemini models"]; g != nil {
		q.FiveHour, q.Weekly = g.FiveHour, g.Weekly
	}
	q.Available = len(q.Groups) > 0
	if !q.Available {
		q.Error = "Provider /usage did not expose recognized model quota windows"
	}
	return q
}
