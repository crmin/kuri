package accesslog

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

const (
	DefaultSizeMiB  = 100
	MaxSizeMiB      = 512
	DefaultAgeHours = 72
	Filename        = "access.log"
)

type Options struct {
	Directory        string
	DefaultDirectory string
	MaxBytes         int64
	MaxAge           time.Duration
}

type Connection struct {
	ConfigID   string `json:"config_id"`
	Alias      string `json:"alias"`
	Context    string `json:"context"`
	LocalAddr  string `json:"local_addr"`
	LocalPort  int    `json:"local_port"`
	Namespace  string `json:"namespace"`
	Protocol   string `json:"protocol"`
	RemotePort int32  `json:"remote_port"`
	Service    string `json:"service"`
}

type Event struct {
	Time    time.Time `json:"time"`
	Event   string    `json:"event"`
	PID     int       `json:"pid,omitempty"`
	Mode    string    `json:"mode,omitempty"`
	Domain  string    `json:"domain,omitempty"`
	Success *bool     `json:"success,omitempty"`
	Reason  string    `json:"reason,omitempty"`
	*Connection
}

type record struct {
	offset, size int64
	time         time.Time
}

// Writer owns the access log. The server holds its process lock for the entire
// lifetime of the Writer, including the initial scan and final shutdown entry.
type Writer struct {
	mu      sync.Mutex
	console *Console
	now     func() time.Time
	logFile
}

type logFile struct {
	path          string
	directoryInfo os.FileInfo
	custom        bool
	info          os.FileInfo
	maxBytes      int64
	maxAge        time.Duration

	records     []record
	oldest      time.Time
	size        int64
	needsRepair bool
}

func Open(options Options, console *Console) (*Writer, error) {
	candidate, err := openLog(options, nil)
	if err != nil {
		return nil, err
	}
	return &Writer{console: console, now: time.Now, logFile: candidate.file}, nil
}

// PreparedLog is published by the daemon only after its settings snapshot
// and listener are confirmed. Opening the candidate leaves the old log usable.
type PreparedLog struct {
	file       logFile
	reuseIndex bool
}

func (w *Writer) Prepare(options Options) (PreparedLog, error) {
	w.mu.Lock()
	current := w.directoryInfo
	w.mu.Unlock()
	return openLog(options, current)
}

// Publish acquires the writer lock before the caller acquires its publication
// locks. The caller installs the verified state only after its own checks pass.
func (w *Writer) Publish(prepared PreparedLog, publish func(install func()) error) error {
	w.mu.Lock()
	defer w.mu.Unlock()
	next := prepared.file
	if prepared.reuseIndex {
		if !os.SameFile(w.directoryInfo, next.directoryInfo) {
			return errors.New("The active log directory changed before settings could be applied.")
		}
		next.info, next.records = w.info, w.records
		next.oldest, next.size, next.needsRepair = w.oldest, w.size, w.needsRepair
	}
	if err := next.checkDirectory(); err != nil {
		return err
	}
	if err := next.checkDestination(); err != nil {
		return err
	}
	return publish(func() { w.logFile = next })
}

// Validate checks a destination before saving it without building an index.
func Validate(options Options) error {
	target, err := resolveLog(options)
	if err != nil {
		return logDirectoryError(options, err)
	}
	return logDirectoryError(options, target.inspect(false))
}

func openLog(options Options, current os.FileInfo) (PreparedLog, error) {
	target, err := resolveLog(options)
	if err != nil {
		return PreparedLog{}, logDirectoryError(options, err)
	}
	if current != nil && os.SameFile(current, target.directoryInfo) {
		return PreparedLog{file: target, reuseIndex: true}, nil
	}
	if err := target.inspect(true); err != nil {
		return PreparedLog{}, logDirectoryError(options, err)
	}
	return PreparedLog{file: target}, nil
}

func logDirectoryError(options Options, err error) error {
	if err == nil {
		return nil
	}
	return fmt.Errorf("Could not use the log directory %q: %w", options.Directory, err)
}

func resolveLog(options Options) (logFile, error) {
	dir, err := filepath.EvalSymlinks(options.Directory)
	if err != nil {
		return logFile{}, err
	}
	info, err := os.Stat(dir)
	if err != nil {
		return logFile{}, err
	}
	if !info.IsDir() {
		return logFile{}, errors.New("Choose an existing directory.")
	}
	defaultDir, _ := filepath.EvalSymlinks(options.DefaultDirectory)
	return logFile{
		path: filepath.Join(dir, Filename), directoryInfo: info,
		custom:   dir != defaultDir,
		maxBytes: options.MaxBytes, maxAge: options.MaxAge,
	}, nil
}

func regularLog(info os.FileInfo) error {
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !info.Mode().IsRegular() || !ok || int(stat.Uid) != os.Geteuid() || stat.Nlink != 1 {
		return errors.New("access.log must be a regular file owned by the current user without other links.")
	}
	return nil
}

func openRegularLog(path string, flags int) (*os.File, os.FileInfo, error) {
	if flags&os.O_EXCL == 0 {
		info, err := os.Lstat(path)
		if err != nil {
			return nil, nil, err
		}
		if err := regularLog(info); err != nil {
			return nil, nil, err
		}
	}
	file, err := os.OpenFile(path, flags|unix.O_NOFOLLOW|unix.O_NONBLOCK, 0600)
	if err != nil {
		return nil, nil, err
	}
	info, err := file.Stat()
	if err == nil {
		err = regularLog(info)
	}
	if err != nil {
		return nil, nil, errors.Join(err, file.Close())
	}
	return file, info, nil
}

func (w *logFile) checkCurrent(info os.FileInfo) error {
	if w.info == nil || !os.SameFile(w.info, info) || w.size != info.Size() {
		return errors.New("access.log changed outside kuri.")
	}
	return nil
}

func (w *logFile) checkDirectory() error {
	info, err := os.Stat(filepath.Dir(w.path))
	if err != nil {
		return err
	}
	if !os.SameFile(w.directoryInfo, info) {
		return errors.New("The log directory changed outside kuri.")
	}
	return nil
}

func (w *logFile) checkDestination() error {
	info, err := os.Lstat(w.path)
	if w.info == nil && errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if err := regularLog(info); err != nil {
		return err
	}
	return w.checkCurrent(info)
}

func (w *logFile) add(entry record) {
	w.records = append(w.records, entry)
	if w.oldest.IsZero() || entry.time.Before(w.oldest) {
		w.oldest = entry.time
	}
}

func (w *Writer) Write(event Event) error {
	w.mu.Lock()
	defer w.mu.Unlock()

	now := w.now().UTC()
	if event.Time.IsZero() {
		event.Time = now
	} else {
		event.Time = event.Time.UTC()
	}
	jsonLine, err := json.Marshal(event)
	if err != nil {
		return err
	}
	line := append(jsonLine, '\n')
	if int64(len(line)) > w.maxBytes {
		return errors.New("access log entry exceeds the file size limit")
	}

	cutoff := now.Add(-w.maxAge)
	newLine := line
	if event.Time.Before(cutoff) {
		newLine = nil
	}
	expired := !w.oldest.IsZero() && w.oldest.Before(cutoff)
	if expired {
		// Make room for the next expirations in the same file replacement.
		cutoff = cutoff.Add(min(time.Hour, w.maxAge/16))
	}
	if w.needsRepair || expired || w.size+int64(len(newLine)) > w.maxBytes {
		err = w.compact(cutoff, event.Time, newLine)
	} else if len(newLine) > 0 {
		err = w.append(event.Time, newLine)
	}
	if w.info != nil && len(newLine) > 0 && errors.Is(err, os.ErrNotExist) {
		err = w.resumeMissing(event.Time, newLine)
	}
	if err != nil {
		return fmt.Errorf("write access log: %w", err)
	}
	w.console.Enqueue(line)
	return nil
}

func (w *logFile) resumeMissing(timestamp time.Time, line []byte) error {
	if err := w.checkDirectory(); err != nil {
		return err
	}
	fresh := *w
	fresh.info, fresh.records = nil, nil
	fresh.oldest, fresh.size, fresh.needsRepair = time.Time{}, 0, false
	err := fresh.append(timestamp, line) // Creates exclusively when info is nil.
	if fresh.info != nil {
		*w = fresh
	}
	return err
}

func (w *logFile) append(timestamp time.Time, line []byte) error {
	flags := os.O_WRONLY | os.O_APPEND
	if w.info == nil {
		flags |= os.O_CREATE | os.O_EXCL
	}
	file, info, err := openRegularLog(w.path, flags)
	if err != nil {
		return err
	}
	if w.info != nil {
		if err := w.checkCurrent(info); err != nil {
			return errors.Join(err, file.Close())
		}
	}
	w.info = info
	n, err := file.Write(line)
	if err != nil || n != len(line) {
		if err == nil {
			err = io.ErrShortWrite
		}
		return errors.Join(err, file.Truncate(w.size), file.Close())
	}
	w.add(record{w.size, int64(n), timestamp})
	w.size += int64(n)
	return file.Close()
}

func (w *logFile) compact(cutoff, timestamp time.Time, line []byte) error {
	keep := make([]record, 0, len(w.records)+1)
	total := int64(len(line))
	for _, entry := range w.records {
		if !entry.time.Before(cutoff) {
			keep = append(keep, entry)
			total += entry.size
		}
	}
	if total > w.maxBytes {
		target := max(w.maxBytes-w.maxBytes/10, int64(len(line)))
		for total > target {
			total -= keep[0].size
			keep = keep[1:]
		}
	}

	var original *os.File
	if len(keep) > 0 {
		var info os.FileInfo
		var err error
		original, info, err = openRegularLog(w.path, os.O_RDONLY)
		if err != nil {
			return err
		}
		defer original.Close()
		if err := w.checkCurrent(info); err != nil {
			return err
		}
	} else if err := w.checkDestination(); err != nil {
		return err
	}
	replacement, err := os.CreateTemp(filepath.Dir(w.path), ".access-*.tmp")
	if err != nil {
		return err
	}
	defer replacement.Close()
	defer os.Remove(replacement.Name())

	var offset int64
	for i := 0; i < len(keep); {
		start := keep[i].offset
		end := start + keep[i].size
		j := i + 1
		for j < len(keep) && keep[j].offset == end {
			end += keep[j].size
			j++
		}
		if _, err := io.CopyN(replacement, io.NewSectionReader(original, start, end-start), end-start); err != nil {
			return err
		}
		for ; i < j; i++ {
			keep[i].offset = offset
			offset += keep[i].size
		}
	}
	if len(line) > 0 {
		if _, err := replacement.Write(line); err != nil {
			return err
		}
		keep = append(keep, record{offset, int64(len(line)), timestamp})
	}
	if err := replacement.Sync(); err != nil {
		return err
	}
	replacementInfo, err := replacement.Stat()
	if err != nil {
		return err
	}
	if err := replacement.Close(); err != nil {
		return err
	}
	if w.info == nil {
		// Publish without overwriting a file that appeared after Open.
		if err := os.Link(replacement.Name(), w.path); err != nil {
			return err
		}
	} else {
		if err := w.checkDestination(); err != nil {
			return err
		}
		if err := os.Rename(replacement.Name(), w.path); err != nil {
			return err
		}
	}

	w.info = replacementInfo
	w.oldest = time.Time{}
	w.records = keep[:0]
	for _, entry := range keep {
		w.add(entry)
	}
	w.size = total
	w.needsRepair = false
	return nil
}
