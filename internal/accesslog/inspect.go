package accesslog

import (
	"bufio"
	"bytes"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"time"
)

var errIncompatibleLog = errors.New("The existing access.log is not a complete kuri log. Choose another directory.")

func (w *logFile) inspect(index bool) error {
	if w.custom {
		// Compaction must be able to create a replacement in this directory.
		test, err := os.CreateTemp(filepath.Dir(w.path), ".access-check-*.tmp")
		if err != nil {
			return err
		}
		if err := errors.Join(test.Close(), os.Remove(test.Name())); err != nil {
			return err
		}
	}
	file, info, err := openRegularLog(w.path, os.O_RDWR)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	defer file.Close()
	w.info = info
	if !index && !w.custom {
		return nil
	}

	reader := bufio.NewReaderSize(file, 16*1024)
	for {
		line, size, err := readLogLine(reader, file, w.size, w.custom)
		if err != nil && !errors.Is(err, io.EOF) {
			return fmt.Errorf("read access log: %w", err)
		}
		if size > 0 {
			var timestamp time.Time
			if err == nil && len(line) > 0 {
				timestamp = logTime(line, w.custom)
			}
			if timestamp.IsZero() {
				if w.custom {
					return errIncompatibleLog
				}
				w.needsRepair = true
			} else if index {
				w.add(record{w.size, size, timestamp})
			}
			w.size += size
		}
		if errors.Is(err, io.EOF) {
			return nil
		}
	}
}

// Reuse the reader buffer for ordinary lines. For a long line, establish
// that it is complete and within the largest writable record before allocating.
func readLogLine(reader *bufio.Reader, file *os.File, offset int64, strict bool) ([]byte, int64, error) {
	part, err := reader.ReadSlice('\n')
	size := int64(len(part))
	if !errors.Is(err, bufio.ErrBufferFull) {
		return part, size, err
	}
	const maxLine = MaxSizeMiB * 1024 * 1024
	for errors.Is(err, bufio.ErrBufferFull) {
		part, err = reader.ReadSlice('\n')
		size += int64(len(part))
		if strict && size > maxLine {
			return nil, size, errIncompatibleLog
		}
	}
	if err != nil || size > maxLine {
		return nil, size, err
	}
	line := make([]byte, int(size))
	_, err = file.ReadAt(line, offset)
	if err != nil {
		// A short ReadAt means the file changed during inspection.
		return nil, size, fmt.Errorf("access.log changed while being read: %v", err)
	}
	return line, size, nil
}

func logTime(line []byte, strict bool) time.Time {
	if !strict {
		var entry struct {
			Time time.Time `json:"time"`
		}
		if json.Unmarshal(line, &entry) == nil {
			return entry.Time
		}
		return time.Time{}
	}
	var event Event
	decoder := json.NewDecoder(bytes.NewReader(line))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&event) != nil || len(bytes.TrimSpace(line[decoder.InputOffset():])) != 0 || !validKuriEvent(event) {
		return time.Time{}
	}
	return event.Time
}

func validKuriEvent(event Event) bool {
	switch event.Event {
	case "startup", "stop":
		return event.PID > 0 && (event.Mode == "foreground" || event.Mode == "background") &&
			event.Domain == "" && event.Success == nil && event.Connection == nil &&
			(event.Reason == "" || event.Event == "stop" && event.Reason == "startup client disconnected")
	case "request":
		if event.PID != 0 || event.Mode != "" || event.Success == nil {
			return false
		}
		if !*event.Success {
			return event.Connection == nil && event.Reason != ""
		}
		c := event.Connection
		if c == nil || len(c.ConfigID) != 64 || c.Alias == "" || c.Alias != event.Domain ||
			c.Context == "" || c.Namespace == "" || c.Service == "" || c.LocalAddr != "127.0.0.1" ||
			c.Protocol != "tcp" || c.LocalPort < 1 || c.LocalPort > 65535 || c.RemotePort < 1 || c.RemotePort > 65535 {
			return false
		}
		var fingerprint [32]byte
		_, err := hex.Decode(fingerprint[:], []byte(c.ConfigID))
		return err == nil
	default:
		return false
	}
}
