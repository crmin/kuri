package settings

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func TestLogSettingsDefaultsAndSchema(t *testing.T) {
	store := NewStore(t.TempDir())
	base, err := store.Ensure(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	body, err := os.ReadFile(store.Path())
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(body, []byte("logs:")) || base.RequiredSchemaVersion() != 0 {
		t.Fatalf("defaults require the new schema: %s", body)
	}
	if err := os.WriteFile(store.Path(), append(body, []byte("logs:\n  max_age_hours: 24\n")...), 0600); err != nil {
		t.Fatal(err)
	}
	custom, err := store.Read()
	if err != nil {
		t.Fatal(err)
	}
	if custom.RequiredSchemaVersion() != 4 || custom.ProxyFingerprint() == base.ProxyFingerprint() {
		t.Fatal("custom retention is missing from schema checks or the proxy fingerprint")
	}
}

func TestLogSettingsValidation(t *testing.T) {
	store := NewStore(t.TempDir())
	if _, err := store.Ensure(t.Context()); err != nil {
		t.Fatal(err)
	}
	body, err := os.ReadFile(store.Path())
	if err != nil {
		t.Fatal(err)
	}
	for _, field := range []string{
		"max_size_mib: 0", "max_size_mib: 513", "max_size_mib: 1.5", "max_size_mib: '50'",
		"max_age_hours: -1", "max_age_hours: 8761", "directory: ./tmp", "directory: ''", "unknown: 1",
	} {
		t.Run(field, func(t *testing.T) {
			if err := os.WriteFile(store.Path(), append(body, []byte("logs:\n  "+field+"\n")...), 0600); err != nil {
				t.Fatal(err)
			}
			if _, err := store.Read(); err == nil {
				t.Fatalf("accepted %s", field)
			}
		})
	}
}

func TestAutoHealingDefaultsAndValidation(t *testing.T) {
	var cfg Config
	if err := json.Unmarshal([]byte(`{"port_forward":{"keep_alive_enabled":true}}`), &cfg); err != nil {
		t.Fatal(err)
	}
	if !cfg.PortForward.AutoHealingEnabled() || cfg.PortForward.CheckInterval() != 10*time.Second {
		t.Fatalf("old proxy response has incorrect defaults: %+v", cfg.PortForward)
	}
	store := NewStore(t.TempDir())
	_, saved, err := store.Update(t.Context(), func(current *Config) error {
		return (Edit{AutoHealing: new(false), CheckSeconds: new("21")}).Apply(current)
	})
	if err != nil || saved.PortForward.AutoHealingEnabled() || saved.PortForward.CheckInterval() != 21*time.Second {
		t.Fatalf("save disabled settings: %+v, %v", saved.PortForward, err)
	}
	for _, interval := range []string{"0", "-2", "9223372037"} {
		if err := (Edit{CheckSeconds: &interval}).Apply(&saved); err == nil {
			t.Fatalf("accepted %q", interval)
		}
	}
}

func TestPortRecoveryDecodesLegacyAppliedSettings(t *testing.T) {
	home := t.TempDir()
	store := NewStore(home)
	before := Defaults(home)
	wire, err := json.Marshal(before)
	if err != nil {
		t.Fatal(err)
	}
	var decoded Config
	if err := json.Unmarshal(wire, &decoded); err != nil {
		t.Fatal(err)
	}
	cleanup, err := store.RetainRecovery(t.Context(), "fixture", decoded)
	if err != nil {
		t.Fatal(err)
	}
	defer cleanup()
	recovered, err := store.Recovery("fixture")
	if err != nil || recovered == nil || recovered.Fingerprint() != before.Fingerprint() {
		t.Fatalf("legacy snapshot could not be restored: %+v, %v", recovered, err)
	}
}

func TestProxyPauseExpiresAtNextBoot(t *testing.T) {
	store := NewStore(t.TempDir())
	ctx := t.Context()
	if err := store.setProxyPaused(ctx, "boot-one", true); err != nil {
		t.Fatal(err)
	}
	if paused, err := store.proxyPaused("boot-one"); err != nil || !paused {
		t.Fatalf("current boot: paused=%v, err=%v", paused, err)
	}
	if paused, err := store.proxyPaused("boot-two"); err != nil || paused {
		t.Fatalf("next boot: paused=%v, err=%v", paused, err)
	}
	if enabled, err := store.AutoStart(ctx); err != nil || !enabled {
		t.Fatalf("saved preference: enabled=%v, err=%v", enabled, err)
	}
	if err := store.setProxyPaused(ctx, "boot-one", false); err != nil {
		t.Fatal(err)
	}
	if paused, err := store.proxyPaused("boot-one"); err != nil || paused {
		t.Fatalf("after resume: paused=%v, err=%v", paused, err)
	}
}

func TestPausedPassiveStartSkipsSettingsRead(t *testing.T) {
	boot, err := bootSession()
	if err != nil {
		t.Fatal(err)
	}
	if boot == "" {
		t.Skip("requires a boot session")
	}
	store := NewStore(t.TempDir())
	if err := store.SetProxyPaused(t.Context(), true); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(store.Path(), []byte("general: ["), 0600); err != nil {
		t.Fatal(err)
	}
	if allowed, err := store.PassiveStartAllowed(t.Context()); allowed || err != nil {
		t.Fatalf("paused registration read settings: allowed=%v, err=%v", allowed, err)
	}
	if err := store.SetProxyPaused(t.Context(), false); err != nil {
		t.Fatal(err)
	}
	if allowed, err := store.PassiveStartAllowed(t.Context()); allowed || err == nil {
		t.Fatalf("resumed registration did not read settings: allowed=%v, err=%v", allowed, err)
	}
}

func TestSettingsCreatesDefaultsOnFirstLaunch(t *testing.T) {
	home := t.TempDir()
	store := NewStore(home)
	got, err := store.Ensure(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	if !got.General.AutoStart || got.General.LaunchAtLogin || got.Server.Port != 80 ||
		got.Kubernetes.ConfigPath != filepath.Join(home, ".kube", "config") ||
		got.PortForward.MinPort != 30000 || got.PortForward.MaxPort != 39999 {
		t.Fatalf("built-in defaults: %+v", got)
	}
	info, err := os.Stat(filepath.Join(home, ".kuri", "settings.yaml"))
	if err != nil || info.Mode().Perm() != 0600 {
		t.Fatalf("settings file: %v, %v", info, err)
	}
}

func TestSettingsUpdatePreservesExplicitFalseAndEmptySelections(t *testing.T) {
	store := NewStore(t.TempDir())
	if _, err := store.Ensure(t.Context()); err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	for _, change := range []func(*Config){
		func(c *Config) { c.General.AutoStart = false },
		func(c *Config) { c.Server.Styles = DomainStyles{} },
		func(c *Config) { c.Kubernetes.ExcludedContexts = []string{"dev"} },
	} {
		wg.Go(func() {
			if _, _, err := store.Update(context.Background(), func(c *Config) error { change(c); return nil }); err != nil {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	got, err := store.Read()
	if err != nil || got.General.AutoStart || got.Server.Styles != (DomainStyles{}) ||
		len(got.Kubernetes.ExcludedContexts) != 1 || got.Server.Port != 80 {
		t.Fatalf("merged settings: %+v, %v", got, err)
	}
	start, err := store.AutoStart(t.Context())
	if err != nil || start {
		t.Fatalf("auto-start after committing off: %t %v", start, err)
	}
}

func TestServerSettingsValidateHostAndPort(t *testing.T) {
	cfg := Defaults(t.TempDir())
	cfg.Server.Domain = " Exa_mple.com. "
	cfg.Server.Port = 65535
	cfg.PortForward.Minutes = 0.5
	cfg.PortForward.MaxPort = cfg.PortForward.MinPort
	if err := cfg.Validate(); err != nil || cfg.Server.Domain != "exa_mple.com" ||
		cfg.PortForward.Duration() != 30*time.Second {
		t.Fatalf("validated %+v, %v", cfg, err)
	}
	for _, domain := range []string{" ", "x..com", "http://example.com", "example.com:8080", "user@example.com"} {
		cfg.Server.Domain = domain
		if err := cfg.Validate(); err == nil {
			t.Errorf("accepted invalid service domain %q", domain)
		}
	}
}

func TestAutoStartAdmissionUsesLatestCommittedPolicy(t *testing.T) {
	store := NewStore(t.TempDir())
	if _, err := store.Ensure(t.Context()); err != nil {
		t.Fatal(err)
	}
	locked, permit := make(chan struct{}), make(chan struct{})
	saved := make(chan error, 1)
	go func() {
		_, _, err := store.Update(t.Context(), func(cfg *Config) error {
			close(locked)
			<-permit
			cfg.General.AutoStart = false
			return nil
		})
		saved <- err
	}()
	<-locked
	admitted := make(chan bool, 1)
	go func() {
		ok, err := store.AutoStart(t.Context())
		if err != nil {
			t.Error(err)
		}
		admitted <- ok
	}()
	close(permit)
	if err := <-saved; err != nil {
		t.Fatal(err)
	}
	if <-admitted {
		t.Fatal("automatic start passed after the Off save acquired the lock")
	}
}

func TestKubeconfigChangeResetsContextSelection(t *testing.T) {
	cfg := Defaults(t.TempDir())
	cfg.Kubernetes.ExcludedContexts = []string{"disabled"}
	same := cfg.Kubernetes.ConfigPath
	if err := (Edit{ConfigPath: &same}).Apply(&cfg); err != nil || len(cfg.Kubernetes.ExcludedContexts) != 1 {
		t.Fatalf("same file changed context selection: %+v %v", cfg.Kubernetes, err)
	}
	next := filepath.Join(t.TempDir(), "other")
	if err := (Edit{ConfigPath: &next}).Apply(&cfg); err != nil || len(cfg.Kubernetes.ExcludedContexts) != 0 {
		t.Fatalf("new file did not enable all contexts: %+v %v", cfg.Kubernetes, err)
	}
}

func TestPortForwardDraftsPreserveDisabledValues(t *testing.T) {
	cfg := Defaults(t.TempDir())
	cfg.PortForward.Minutes = 1.5
	cfg.PortForward.Trigger = ForwardOpened
	start, minutes := false, "invalid"
	if err := (Edit{KeepAlive: &start, Minutes: &minutes}).Apply(&cfg); err != nil {
		t.Fatal(err)
	}
	if cfg.PortForward.KeepAlive || cfg.PortForward.Minutes != 1.5 || cfg.PortForward.Trigger != ForwardOpened {
		t.Fatalf("disabled policy replaced stored settings: %+v", cfg.PortForward)
	}
}
