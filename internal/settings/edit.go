package settings

import (
	"errors"
	"slices"
	"strconv"
)

type Edit struct {
	Transfer       *Transfer         `json:"transfer,omitempty"`
	AutoStart      *bool             `json:"auto_start,omitempty"`
	PrepareProxy   bool              `json:"prepare_proxy,omitempty"`
	Register       *bool             `json:"register,omitempty"`
	ConfigPath     *string           `json:"config_path,omitempty"`
	Context        *ContextEdit      `json:"context,omitempty"`
	ContextAliases *ContextAliasEdit `json:"context_aliases,omitempty"`
	Style          *StyleEdit        `json:"style,omitempty"`
	KeepAlive      *bool             `json:"keep_alive,omitempty"`
	AutoHealing    *bool             `json:"auto_healing,omitempty"`
	CheckSeconds   *string           `json:"check_seconds,omitempty"`
	Trigger        *string           `json:"trigger,omitempty"`
	Domain         *string           `json:"domain,omitempty"`
	Port           *string           `json:"port,omitempty"`
	Minutes        *string           `json:"minutes,omitempty"`
	MinPort        *string           `json:"min_port,omitempty"`
	MaxPort        *string           `json:"max_port,omitempty"`
	LogDirectory   *string           `json:"log_directory,omitempty"`
	LogMaxSizeMiB  *string           `json:"log_max_size_mib,omitempty"`
	LogMaxAgeHours *string           `json:"log_max_age_hours,omitempty"`
	Reset          bool              `json:"reset,omitempty"`
}

type ContextAliasEdit struct {
	ConfigPath  string            `json:"config_path"`
	Fingerprint string            `json:"fingerprint"`
	Aliases     map[string]string `json:"aliases"`
}

type ContextEdit struct {
	Name string `json:"name"`
	On   bool   `json:"on"`
}

type StyleEdit struct {
	Name string `json:"name"`
	On   bool   `json:"on"`
}

func (e Edit) Apply(c *Config) error {
	if err := e.applyLogs(&c.Logs); err != nil {
		return LogEditError{err}
	}
	if e.Transfer != nil {
		e.Transfer.Apply(c)
	}
	if e.AutoStart != nil {
		c.General.AutoStart = *e.AutoStart
	}
	if e.ConfigPath != nil && c.Kubernetes.ConfigPath != *e.ConfigPath {
		c.Kubernetes.ConfigPath = *e.ConfigPath
		c.Kubernetes.ExcludedContexts = []string{}
	}
	if e.Context != nil {
		selection := e.Context
		c.Kubernetes.ExcludedContexts = slices.DeleteFunc(slices.Clone(c.Kubernetes.ExcludedContexts),
			func(name string) bool { return name == selection.Name })
		if !selection.On {
			c.Kubernetes.ExcludedContexts = append(c.Kubernetes.ExcludedContexts, selection.Name)
		}
	}
	if aliases := e.ContextAliases; aliases != nil {
		if aliases.ConfigPath != c.Kubernetes.ConfigPath {
			return errors.New("The kubeconfig changed. Reopen the context settings and try again.")
		}
		c.Kubernetes.MergeAliases(aliases.Aliases)
	}
	if e.Style != nil {
		style := e.Style
		switch style.Name {
		case "explicit_context":
			c.Server.Styles.ExplicitContext = style.On
		case "explicit_port":
			c.Server.Styles.ExplicitPort = style.On
		case "current_context":
			c.Server.Styles.CurrentContext = style.On
		default:
			return errors.New("Choose a valid domain style.")
		}
	}
	if e.KeepAlive != nil {
		c.PortForward.KeepAlive = *e.KeepAlive
	}
	if e.AutoHealing != nil {
		c.PortForward.AutoHealing = new(*e.AutoHealing)
	}
	if e.CheckSeconds != nil {
		seconds, err := strconv.Atoi(*e.CheckSeconds)
		if err != nil {
			return errors.New("Enter a positive connection check interval in whole seconds.")
		}
		c.PortForward.CheckSeconds = &seconds
	}
	if e.Trigger != nil {
		c.PortForward.Trigger = *e.Trigger
	}
	if e.Domain != nil {
		c.Server.Domain = *e.Domain
	}
	if e.Port != nil {
		n, err := parsePort(*e.Port)
		if err != nil {
			return errors.New("Enter a server port from 1 to 65535.")
		}
		c.Server.Port = n
	}
	if e.MinPort != nil {
		n, err := parsePort(*e.MinPort)
		if err != nil {
			return errors.New("Enter a minimum port from 1 to 65535.")
		}
		c.PortForward.MinPort = n
	}
	if e.MaxPort != nil {
		n, err := parsePort(*e.MaxPort)
		if err != nil {
			return errors.New("Enter a maximum port from 1 to 65535.")
		}
		c.PortForward.MaxPort = n
	}
	if e.Minutes != nil && c.PortForward.KeepAlive {
		minutes, err := strconv.ParseFloat(*e.Minutes, 64)
		if err != nil {
			return errors.New("Enter a positive keep-alive duration in minutes.")
		}
		c.PortForward.Minutes = minutes
	}
	return c.Validate()
}

func parsePort(value string) (int, error) {
	for _, ch := range value {
		if ch < '0' || ch > '9' {
			return 0, errors.New("port is not an integer")
		}
	}
	n, err := strconv.Atoi(value)
	if err != nil || !ValidPort(n) {
		return 0, errors.New("invalid port")
	}
	return n, nil
}
