package settings

import (
	"errors"
	"fmt"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/crmin/kuri/internal/accesslog"
	"go.yaml.in/yaml/v3"
)

const (
	maxLogSizeMiB  = accesslog.MaxSizeMiB
	maxLogAgeHours = 8760
)

type LogSettings struct {
	Directory   string `yaml:"directory,omitempty" json:"directory"`
	MaxSizeMiB  int    `yaml:"max_size_mib,omitempty" json:"max_size_mib"`
	MaxAgeHours int    `yaml:"max_age_hours,omitempty" json:"max_age_hours"`
}

type LogEditError struct{ error }

func (l *LogSettings) normalize() {
	if l.Directory != "" {
		l.Directory = filepath.Clean(l.Directory)
	}
	if l.MaxSizeMiB == accesslog.DefaultSizeMiB {
		l.MaxSizeMiB = 0
	}
	if l.MaxAgeHours == accesslog.DefaultAgeHours {
		l.MaxAgeHours = 0
	}
}

func (s Store) EffectiveLogs(cfg Config) LogSettings {
	logs := cfg.Logs
	if logs.Directory == "" {
		logs.Directory = s.Directory()
	}
	if logs.MaxSizeMiB == 0 {
		logs.MaxSizeMiB = accesslog.DefaultSizeMiB
	}
	if logs.MaxAgeHours == 0 {
		logs.MaxAgeHours = accesslog.DefaultAgeHours
	}
	return logs
}

func (s Store) LogOptions(cfg Config) accesslog.Options {
	logs := s.EffectiveLogs(cfg)
	return accesslog.Options{
		Directory: logs.Directory, DefaultDirectory: s.Directory(),
		MaxBytes: int64(logs.MaxSizeMiB) * 1024 * 1024,
		MaxAge:   time.Duration(logs.MaxAgeHours) * time.Hour,
	}
}

// Decode explicitly because YAML permits coercing fractions to integers.
func (l *LogSettings) UnmarshalYAML(node *yaml.Node) error {
	if node.Kind != yaml.MappingNode {
		return errors.New("Log settings must be a mapping.")
	}
	seen := make(map[string]bool)
	var edit Edit
	for i := 0; i < len(node.Content); i += 2 {
		key, value := node.Content[i].Value, node.Content[i+1]
		if seen[key] {
			return fmt.Errorf("Duplicate log setting %q.", key)
		}
		seen[key] = true
		if key == "directory" {
			if value.Tag != "!!str" {
				return errors.New("Choose an absolute log directory path.")
			}
			edit.LogDirectory = &value.Value
			continue
		}
		if key != "max_size_mib" && key != "max_age_hours" {
			return fmt.Errorf("Unknown log setting %q.", key)
		}
		var limit int
		if value.Tag != "!!int" || value.Decode(&limit) != nil {
			return fmt.Errorf("Enter a whole number for %s.", key)
		}
		if key == "max_size_mib" {
			edit.LogMaxSizeMiB = new(strconv.Itoa(limit))
		} else {
			edit.LogMaxAgeHours = new(strconv.Itoa(limit))
		}
	}
	return edit.applyLogs(l)
}

func (e Edit) HasLogs() bool {
	return e.LogDirectory != nil || e.LogMaxSizeMiB != nil || e.LogMaxAgeHours != nil
}

func (e Edit) applyLogs(logs *LogSettings) error {
	if e.LogDirectory != nil {
		path := *e.LogDirectory
		if !filepath.IsAbs(path) || strings.ContainsRune(path, 0) {
			return errors.New("Choose an absolute log directory path.")
		}
		logs.Directory = path
	}
	if e.LogMaxSizeMiB != nil {
		size, err := strconv.Atoi(strings.TrimSpace(*e.LogMaxSizeMiB))
		if err != nil || size < 1 || size > maxLogSizeMiB {
			return errors.New("Enter a maximum log size from 1 to 512 MiB.")
		}
		logs.MaxSizeMiB = size
	}
	if e.LogMaxAgeHours != nil {
		age, err := strconv.Atoi(strings.TrimSpace(*e.LogMaxAgeHours))
		if err != nil || age < 1 || age > maxLogAgeHours {
			return errors.New("Enter a maximum log retention from 1 to 8760 hours.")
		}
		logs.MaxAgeHours = age
	}
	return nil
}
