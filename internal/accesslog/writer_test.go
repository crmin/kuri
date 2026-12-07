package accesslog

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func openTestLog(path string, console *Console) (*Writer, error) {
	directory := filepath.Dir(path)
	return Open(Options{
		Directory: directory, DefaultDirectory: directory,
		MaxBytes: DefaultSizeMiB * 1024 * 1024, MaxAge: DefaultAgeHours * time.Hour,
	}, console)
}

func TestCustomLogFileCollisionPreservesContents(t *testing.T) {
	directory := t.TempDir()
	path := filepath.Join(directory, Filename)
	options := Options{
		Directory: directory, DefaultDirectory: t.TempDir(),
		MaxBytes: 1024 * 1024, MaxAge: 24 * time.Hour,
	}
	want := []byte("a log from another program\n")
	if err := os.WriteFile(path, want, 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := Open(options, nil); err == nil {
		t.Fatal("accepted a foreign access.log")
	}
	if got, err := os.ReadFile(path); err != nil || !bytes.Equal(got, want) {
		t.Fatalf("foreign file changed: %q, %v", got, err)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	target := filepath.Join(t.TempDir(), "target")
	if err := os.WriteFile(target, want, 0600); err != nil {
		t.Fatal(err)
	}
	writer, err := Open(options, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, path); err != nil {
		t.Fatal(err)
	}
	event := Event{Event: "startup", PID: 123, Mode: "foreground"}
	if err := writer.Write(event); err == nil {
		t.Fatal("accepted a link substituted after preparation")
	}
	if _, err := Open(options, nil); err == nil {
		t.Fatal("accepted a linked access.log")
	}
	if got, err := os.ReadFile(target); err != nil || !bytes.Equal(got, want) {
		t.Fatalf("link target changed: %q, %v", got, err)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, nil, 0600); err != nil {
		t.Fatal(err)
	}
	writer, err = Open(options, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := writer.Write(event); err != nil {
		t.Fatal(err)
	}
	writer, err = Open(options, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := writer.Write(Event{Event: "stop", PID: 123, Mode: "foreground"}); err != nil {
		t.Fatal(err)
	}
	if got := events(t, path); len(got) != 2 || got[0].Event != "startup" || got[1].Event != "stop" {
		t.Fatalf("could not resume a valid kuri log: %+v", got)
	}
}

func TestCustomLogRejectsForeignJSONBeforeRetention(t *testing.T) {
	directory := t.TempDir()
	path := filepath.Join(directory, Filename)
	options := Options{Directory: directory, DefaultDirectory: t.TempDir(), MaxBytes: 1 << 20, MaxAge: time.Hour}
	for _, row := range []string{
		`{"time":"2000-01-01T00:00:00Z","event":"request","success":true,"app":"other"}`,
		`{"time":"2000-01-01T00:00:00Z","event":"request","success":true}`,
		`{"time":"2000-01-01T00:00:00Z","event":"request","success":false}`,
		`{"time":"2000-01-01T00:00:00Z","event":"stop","mode":"foreground","pid":42,"app":"other"}`,
	} {
		t.Run(row, func(t *testing.T) {
			original := []byte(row + "\n")
			if err := os.WriteFile(path, original, 0600); err != nil {
				t.Fatal(err)
			}
			if _, err := Open(options, nil); err == nil {
				t.Fatal("accepted foreign JSON")
			}
			if err := Validate(options); err == nil {
				t.Fatal("destination validation accepted foreign JSON")
			}
			if got, err := os.ReadFile(path); err != nil || !bytes.Equal(got, original) {
				t.Fatalf("foreign file changed: %q, %v", got, err)
			}
		})
	}
}

func TestCustomLogKeepsCompleteLegacyEvents(t *testing.T) {
	directory := t.TempDir()
	path := filepath.Join(directory, Filename)
	options := Options{Directory: directory, DefaultDirectory: t.TempDir(), MaxBytes: 1 << 20, MaxAge: time.Hour}
	now := time.Now().UTC()
	success := Event{Time: now, Event: "request", Domain: "api.dev.kuri.localhost", Success: new(true),
		Connection: &Connection{ConfigID: strings.Repeat("ab", 32), Alias: "api.dev.kuri.localhost",
			Context: strings.Repeat("a", 24*1024), LocalAddr: "127.0.0.1", LocalPort: 30000, Namespace: "dev",
			Protocol: "tcp", RemotePort: 8080, Service: "api"}}
	var original bytes.Buffer
	encoder := json.NewEncoder(&original)
	for _, event := range []Event{
		{Time: now, Event: "startup", PID: 42, Mode: "background"},
		{Time: now, Event: "request", Success: new(false), Reason: "invalid host"},
		success,
		{Time: now, Event: "stop", PID: 42, Mode: "background", Reason: "startup client disconnected"},
	} {
		if err := encoder.Encode(event); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(path, original.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	candidate, err := resolveLog(options)
	if err != nil {
		t.Fatal(err)
	}
	if err := candidate.inspect(false); err != nil || len(candidate.records) != 0 {
		t.Fatalf("validation indexed or rejected a complete legacy log: %v", err)
	}
	writer, err := Open(options, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := writer.Write(Event{Event: "startup", PID: 43, Mode: "background"}); err != nil {
		t.Fatal(err)
	}
	if contents, err := os.ReadFile(path); err != nil || !bytes.HasPrefix(contents, original.Bytes()) {
		t.Fatalf("existing log was changed: %v", err)
	}
	if err := os.WriteFile(path, []byte(strings.Repeat("x", 50000)), 0600); err != nil {
		t.Fatal(err)
	}
	if err := Validate(options); err == nil {
		t.Fatal("accepted a long unterminated file")
	}
}

func TestLogRetentionBeforeAppend(t *testing.T) {
	path := filepath.Join(t.TempDir(), "access.log")
	log, err := openTestLog(path, nil)
	if err != nil {
		t.Fatal(err)
	}
	origin := time.Date(2026, 11, 20, 0, 0, 0, 0, time.UTC)
	now := origin
	log.now = func() time.Time { return now }
	write := func(name string) {
		t.Helper()
		if err := log.Write(Event{Event: name}); err != nil {
			t.Fatal(err)
		}
	}
	write("first")
	now = origin.Add(2 * time.Hour)
	write("second")
	now = origin.Add(72 * time.Hour)
	write("third")
	if got := events(t, path); len(got) != 3 || got[0].Event != "first" {
		t.Fatalf("72-hour boundary: %+v", got)
	}
	now = now.Add(time.Second)
	write("last")
	got := events(t, path)
	if len(got) != 3 || got[0].Event != "second" || got[2].Event != "last" {
		t.Fatalf("invalid order or retention: %+v", got)
	}

	// Simulate a restart over an existing file, then make it exceed capacity
	// by exactly one byte after adding a new entry.
	log, err = openTestLog(path, nil)
	if err != nil {
		t.Fatal(err)
	}
	log.now = func() time.Time { return now }
	extra, _ := json.Marshal(Event{Time: now, Event: "appended"})
	stat, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	log.maxBytes = stat.Size() + int64(len(extra))
	write("appended")
	got = events(t, path)
	if len(got) != 3 || got[0].Event != "third" || got[2].Event != "appended" {
		t.Fatalf("capacity trimming did not preserve the latest lines in order: %+v", got)
	}
}

func TestConcurrentLogWritesMirrorInFileOrder(t *testing.T) {
	path := filepath.Join(t.TempDir(), "access.log")
	var console bytes.Buffer
	relay := NewConsole(&console)
	relay.Start()
	log, err := openTestLog(path, relay)
	if err != nil {
		t.Fatal(err)
	}
	var workers sync.WaitGroup
	for i := range 30 {
		workers.Go(func() {
			if err := log.Write(Event{Event: "startup", PID: i + 1}); err != nil {
				t.Error(err)
			}
		})
	}
	workers.Wait()
	if err := relay.Close(t.Context()); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if err != nil || !bytes.Equal(data, console.Bytes()) || len(events(t, path)) != 30 {
		t.Fatalf("incomplete or disordered console fanout: %v", err)
	}
}

func TestLogSizeCompactionLeavesHeadroom(t *testing.T) {
	for _, capBytes := range []int64{128 * 1024, 100 * 1024 * 1024} {
		t.Run(fmt.Sprint(capBytes), func(t *testing.T) {
			testLogCompaction(t, capBytes, 8)
		})
	}
}

func TestRepeatedWritesStayBelowCompactionThreshold(t *testing.T) {
	testLogCompaction(t, 2*1024*1024, 256)
}

func testLogCompaction(t *testing.T, capBytes int64, count int) {
	t.Helper()
	path := filepath.Join(t.TempDir(), "access.log")
	now := time.Date(2026, 12, 7, 0, 0, 0, 0, time.UTC)
	entry := Event{Time: now, Event: strings.Repeat("x", 256)}
	line, err := json.Marshal(entry)
	if err != nil {
		t.Fatal(err)
	}
	line = append(line, '\n')
	seed := bytes.Repeat(line, int(capBytes)/len(line))
	if err := os.WriteFile(path, seed, 0600); err != nil {
		t.Fatal(err)
	}
	writer, err := openTestLog(path, nil)
	if err != nil {
		t.Fatal(err)
	}
	writer.maxBytes = capBytes
	writer.now = func() time.Time { return now }
	before, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	var replacements int
	var logicalBytes int64
	start := time.Now()
	for range count {
		if err := writer.Write(Event{Time: now, Event: entry.Event}); err != nil {
			t.Fatal(err)
		}
		after, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		if os.SameFile(before, after) {
			logicalBytes += after.Size() - before.Size()
		} else {
			replacements++
			logicalBytes += after.Size()
		}
		before = after
	}
	t.Logf("cap=%d requests=%d new=%d logical=%d replacements=%d latency_total=%s", capBytes, count, count*len(line), logicalBytes, replacements, time.Since(start))
	if replacements != 1 || before.Size() > capBytes {
		t.Fatalf("got %d replacements, file size %d; want one replacement, size <= %d", replacements, before.Size(), capBytes)
	}
}

func TestLogAgeCompactionPrunesUpcomingExpirations(t *testing.T) {
	path := filepath.Join(t.TempDir(), "access.log")
	writer, err := openTestLog(path, nil)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Date(2026, 12, 7, 0, 0, 0, 0, time.UTC)
	writer.now = func() time.Time { return now }
	for _, event := range []Event{
		{Time: now, Event: "retained"},
		{Time: now.Add(-72 * time.Hour), Event: "expires first"},
		{Time: now.Add(-71*time.Hour - 30*time.Minute), Event: "expires soon"},
	} {
		if err := writer.Write(event); err != nil {
			t.Fatal(err)
		}
	}
	now = now.Add(time.Second)
	if err := writer.Write(Event{Event: "new"}); err != nil {
		t.Fatal(err)
	}
	if got := events(t, path); len(got) != 2 || got[0].Event != "retained" || got[1].Event != "new" {
		t.Fatalf("unexpected retained events: %+v", got)
	}
}

func TestLogRetainsOversizedButAllowedEntry(t *testing.T) {
	path := filepath.Join(t.TempDir(), "access.log")
	writer, err := openTestLog(path, nil)
	if err != nil {
		t.Fatal(err)
	}
	writer.now = func() time.Time { return time.Unix(0, 0) }
	writer.maxBytes = 1024
	if err := writer.Write(Event{Event: strings.Repeat("x", 256)}); err != nil {
		t.Fatal(err)
	}
	large := strings.Repeat("y", 960)
	if err := writer.Write(Event{Event: large}); err != nil {
		t.Fatal(err)
	}
	if got := events(t, path); len(got) != 1 || got[0].Event != large {
		t.Fatalf("large valid entry should be retained")
	}
}

func TestLogRepairDoesNotPruneUnexpiredEntries(t *testing.T) {
	path := filepath.Join(t.TempDir(), "access.log")
	now := time.Date(2026, 12, 7, 0, 0, 0, 0, time.UTC)
	line, err := json.Marshal(Event{Time: now.Add(-71*time.Hour - 30*time.Minute), Event: "valid"})
	if err != nil {
		t.Fatal(err)
	}
	original := append(line, []byte("\n{\"event\":")...)
	if err := os.WriteFile(path, original, 0600); err != nil {
		t.Fatal(err)
	}
	writer, err := openTestLog(path, nil)
	if err != nil {
		t.Fatal(err)
	}
	writer.now = func() time.Time { return now }
	moved := path + ".backup"
	if err := os.Rename(path, moved); err != nil {
		t.Fatal(err)
	}
	foreign := []byte("another program's log\n")
	if err := os.WriteFile(path, foreign, 0600); err != nil {
		t.Fatal(err)
	}
	if err := writer.Write(Event{Event: "failed"}); err == nil {
		t.Fatal("expected file replacement to fail")
	}
	if got, err := os.ReadFile(path); err != nil || !bytes.Equal(got, foreign) {
		t.Fatalf("replacement file was modified: %q, %v", got, err)
	}
	if err := os.Rename(moved, path); err != nil {
		t.Fatal(err)
	}
	if err := writer.Write(Event{Event: "retried"}); err != nil {
		t.Fatal(err)
	}
	if got := events(t, path); len(got) != 2 || got[0].Event != "valid" || got[1].Event != "retried" {
		t.Fatalf("unexpected events after recovery: %+v", got)
	}
}

func TestAppendRepairsTruncatedPreviousLine(t *testing.T) {
	path := filepath.Join(t.TempDir(), "access.log")
	if err := os.WriteFile(path, []byte(`{"event":`), 0600); err != nil {
		t.Fatal(err)
	}
	log, err := openTestLog(path, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := log.Write(Event{Event: "startup"}); err != nil {
		t.Fatal(err)
	}
	if got := events(t, path); len(got) != 1 || got[0].Event != "startup" {
		t.Fatalf("existing partial JSON corrupted following entry: %+v", got)
	}
}

func TestLogFollowsRenamedDirectory(t *testing.T) {
	root := t.TempDir()
	oldDir := filepath.Join(root, "old")
	newDir := filepath.Join(root, "new")
	if err := os.Mkdir(oldDir, 0700); err != nil {
		t.Fatal(err)
	}
	options := Options{Directory: oldDir, DefaultDirectory: root, MaxBytes: 1 << 20, MaxAge: time.Hour}
	writer, err := Open(options, nil)
	if err != nil {
		t.Fatal(err)
	}
	event := Event{Event: "startup", PID: 42, Mode: "foreground"}
	if err := writer.Write(event); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(oldDir, newDir); err != nil {
		t.Fatal(err)
	}
	options.Directory = newDir
	options.MaxBytes = 2 << 20
	prepared, err := writer.Prepare(options)
	if err != nil {
		t.Fatal(err)
	}
	save := func(install func()) error {
		install()
		return nil
	}
	path := filepath.Join(newDir, Filename)
	moved := path + ".original"
	if err := os.Rename(path, moved); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("external file"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := writer.Publish(prepared, save); err == nil {
		t.Fatal("published a different file at the renamed directory")
	}
	if err := os.Rename(moved, path); err != nil {
		t.Fatal(err)
	}
	if err := writer.Publish(prepared, save); err != nil {
		t.Fatal(err)
	}
	event.Event = "stop"
	if err := writer.Write(event); err != nil {
		t.Fatal(err)
	}
	if got := events(t, path); len(got) != 2 || got[0].Event != "startup" || got[1].Event != "stop" {
		t.Fatalf("renamed log did not continue: %+v", got)
	}
}

func TestLogRecoversAfterFileRemoval(t *testing.T) {
	for _, maxAge := range []time.Duration{time.Hour, time.Second} {
		t.Run(maxAge.String(), func(t *testing.T) {
			directory := t.TempDir()
			path := filepath.Join(directory, Filename)
			writer, err := Open(Options{Directory: directory, DefaultDirectory: directory, MaxBytes: 1 << 20, MaxAge: maxAge}, nil)
			if err != nil {
				t.Fatal(err)
			}
			now := time.Now().UTC()
			writer.now = func() time.Time { return now }
			if err := writer.Write(Event{Event: "first"}); err != nil {
				t.Fatal(err)
			}
			if err := os.Rename(path, path+".old"); err != nil {
				t.Fatal(err)
			}
			now = now.Add(2 * time.Second)
			for _, name := range []string{"new", "next"} {
				if err := writer.Write(Event{Event: name}); err != nil {
					t.Fatal(err)
				}
			}
			if got := events(t, path); len(got) != 2 || got[0].Event != "new" || got[1].Event != "next" {
				t.Fatalf("log did not resume: %+v", got)
			}
			if got := events(t, path+".old"); len(got) != 1 || got[0].Event != "first" {
				t.Fatalf("previous log was changed: %+v", got)
			}
		})
	}
}

func TestLogPublishLeavesWriterUnchangedWhenCommitFails(t *testing.T) {
	directory := t.TempDir()
	path := filepath.Join(directory, Filename)
	options := Options{Directory: directory, DefaultDirectory: directory, MaxBytes: 1 << 20, MaxAge: time.Hour}
	writer, err := Open(options, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := writer.Write(Event{Event: "original"}); err != nil {
		t.Fatal(err)
	}
	options.Directory = t.TempDir()
	prepared, err := writer.Prepare(options)
	if err != nil {
		t.Fatal(err)
	}
	sentinel := errors.New("settings changed before publication")
	if err := writer.Publish(prepared, func(func()) error { return sentinel }); !errors.Is(err, sentinel) {
		t.Fatalf("publish returned %v", err)
	}
	if err := writer.Write(Event{Event: "after failed publication"}); err != nil {
		t.Fatal(err)
	}
	if got := events(t, path); len(got) != 2 {
		t.Fatalf("old writer did not remain active: %+v", got)
	}
	if _, err := os.Stat(filepath.Join(options.Directory, Filename)); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("failed publication wrote to the new destination: %v", err)
	}
}

func events(t *testing.T, path string) []Event {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var result []Event
	for _, line := range bytes.Split(bytes.TrimSpace(data), []byte("\n")) {
		var event Event
		if err := json.Unmarshal(line, &event); err != nil {
			t.Fatal(err)
		}
		result = append(result, event)
	}
	return result
}

type heldConsole struct {
	entered chan struct{}
	release chan struct{}
}

func (sink heldConsole) Write(line []byte) (int, error) {
	select {
	case sink.entered <- struct{}{}:
	default:
	}
	<-sink.release
	return len(line), nil
}

func TestBlockedConsoleLeavesFileLoggingAvailable(t *testing.T) {
	sink := heldConsole{entered: make(chan struct{}, 1), release: make(chan struct{})}
	defer close(sink.release)
	console := NewConsole(sink)
	console.Start()
	path := filepath.Join(t.TempDir(), "access.log")
	log, err := openTestLog(path, console)
	if err != nil {
		t.Fatal(err)
	}

	if err := log.Write(Event{Event: "startup"}); err != nil {
		t.Fatal(err)
	}
	select {
	case <-sink.entered:
	case <-time.After(time.Second):
		t.Fatal("console did not receive startup")
	}

	written := make(chan error, 1)
	go func() {
		for range consoleQueueSize + 1 {
			if err := log.Write(Event{Event: "request"}); err != nil {
				written <- err
				return
			}
		}
		written <- log.Write(Event{Event: "stop"})
	}()
	select {
	case err := <-written:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("a stalled console blocked file appends")
	}
	flush, cancel := context.WithTimeout(t.Context(), 20*time.Millisecond)
	defer cancel()
	if err := console.Close(flush); err == nil {
		t.Fatal("undelivered console logs were not reported")
	}
	got := events(t, path)
	if len(got) != consoleQueueSize+3 || got[len(got)-1].Event != "stop" {
		t.Fatal("file is missing lines or the stop event")
	}
}
