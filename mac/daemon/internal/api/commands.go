package api

import (
	"errors"
	"fmt"
	"math"
	"slices"
	"strings"
	"unicode/utf8"
)

func Validate(c map[string]any) error {
	t, _ := c["type"].(string)
	allowed := map[string]string{"move": "dx|dy|sensitivity|acceleration", "scroll": "dx|dy", "click": "button", "text": "text", "key": "key|modifiers", "volume": "value", "brightness": "value", "mute": "enabled", "audio_device": "direction|device", "media": "action", "power": "action"}
	if fields, ok := allowed[t]; ok {
		for key := range c {
			if key != "type" && key != "id" && !slices.Contains(strings.Split(fields, "|"), key) {
				return fmt.Errorf("unexpected field %q", key)
			}
		}
	}
	if id, present := c["id"]; present && id != nil {
		v, ok := id.(string)
		if !ok || len(v) > 128 {
			return errors.New("invalid command ID")
		}
	}

	num := func(k string, min, max float64) bool {
		n, ok := c[k].(float64)
		return ok && !math.IsNaN(n) && !math.IsInf(n, 0) && n >= min && n <= max
	}
	one := func(k, allowed string) bool {
		s, ok := c[k].(string)
		if !ok {
			return false
		}
		for _, candidate := range strings.Split(allowed, "|") {
			if candidate == s {
				return true
			}
		}
		return false
	}
	switch t {
	case "move", "scroll":
		if !num("dx", -2000, 2000) || !num("dy", -2000, 2000) {
			return errors.New("invalid delta")
		}
		if t == "move" {
			if _, ok := c["sensitivity"]; ok && !num("sensitivity", .1, 5) {
				return errors.New("invalid sensitivity")
			}
			if _, ok := c["acceleration"]; ok && !num("acceleration", 0, 2) {
				return errors.New("invalid acceleration")
			}
		}
	case "click":
		if !one("button", "left|right") {
			return errors.New("invalid button")
		}
	case "text":
		s, ok := c["text"].(string)
		if !ok || len(s) > 4096 || !utf8.ValidString(s) {
			return errors.New("invalid text")
		}
	case "key":
		if !one("key", "backspace|return|escape|c|v|w|q|space") {
			return errors.New("invalid key")
		}
		if mods, ok := c["modifiers"].([]any); ok {
			if len(mods) > 4 {
				return errors.New("invalid modifiers")
			}
			for _, m := range mods {
				if m != "cmd" && m != "shift" && m != "alt" && m != "ctrl" {
					return errors.New("invalid modifier")
				}
			}
		} else if c["modifiers"] != nil {
			return errors.New("invalid modifiers")
		}
	case "volume", "brightness":
		if !num("value", 0, 1) {
			return errors.New("invalid level")
		}
	case "mute":
		if _, ok := c["enabled"].(bool); !ok {
			return errors.New("invalid mute state")
		}
	case "audio_device":
		if !one("direction", "input|output") {
			return errors.New("invalid direction")
		}
		s, ok := c["device"].(string)
		if !ok || len(s) > 20 || s == "" {
			return errors.New("invalid device")
		}
		for _, v := range s {
			if v < '0' || v > '9' {
				return errors.New("invalid device")
			}
		}
	case "media":
		if !one("action", "play_pause|next|previous") {
			return errors.New("invalid media action")
		}
	case "power":
		if !one("action", "lock|unlock|sleep|wake|reboot|shutdown") {
			return errors.New("invalid power action")
		}
	default:
		return fmt.Errorf("unknown command type %q", t)
	}
	return nil
}
