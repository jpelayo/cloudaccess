// Apache 2 license - developer@infinitecontext.com

package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// modeOf is a file's permissions on the server's own disk.
func modeOf(t *testing.T, file string) os.FileMode {
	t.Helper()
	info, err := os.Lstat(file)
	if err != nil {
		t.Fatal(err)
	}
	return info.Mode().Perm()
}

// A program inside an app has to arrive able to run, or the app won't open.
func TestAnExecutableKeepsItsBitOverSFTP(t *testing.T) {
	for _, encrypted := range []bool{false, true} {
		t.Run(fmt.Sprintf("encrypted-%v", encrypted), func(t *testing.T) {
			folder := t.TempDir()
			config := startSFTP(t, folder)
			if encrypted {
				config.Encrypted, config.VaultPassword, config.CreateVault = true, interopPassword, true
			}
			d := openSFTP(t, config)

			saveWith(t, d, []byte("#!/bin/sh\necho hi\n"), "run.sh", "", fileInput{Executable: true})
			saveWith(t, d, []byte("just text"), "notes.txt", "", fileInput{})

			items, err := d.list(context.Background(), "")
			if err != nil {
				t.Fatal(err)
			}
			runnableNames := map[string]bool{}
			for _, item := range items {
				runnableNames[item.Path] = item.Executable
			}
			if !runnableNames["run.sh"] {
				t.Error("a file saved as runnable isn't listed as one")
			}
			if runnableNames["notes.txt"] {
				t.Error("a plain file is listed as runnable")
			}
			if !encrypted {
				if mode := modeOf(t, filepath.Join(folder, "run.sh")); mode&0o100 == 0 {
					t.Errorf("run.sh is %v on the server", mode)
				}
				if mode := modeOf(t, filepath.Join(folder, "notes.txt")); mode&0o111 != 0 {
					t.Errorf("notes.txt is %v on the server", mode)
				}
			}
		})
	}
}

// Editing a file from the Mac sends new bytes, never new permissions. Before this, a save replaced
// the file with an upload that had the server's default ones.
func TestASaveKeepsTheServersPermissions(t *testing.T) {
	folder := t.TempDir()
	for name, mode := range map[string]os.FileMode{"private.txt": 0o600, "tool": 0o750, "shared.txt": 0o664} {
		if err := os.WriteFile(filepath.Join(folder, name), []byte("before"), mode); err != nil {
			t.Fatal(err)
		}
		if err := os.Chmod(filepath.Join(folder, name), mode); err != nil {
			t.Fatal(err)
		}
	}
	d := openSFTP(t, startSFTP(t, folder))
	for name, mode := range map[string]os.FileMode{"private.txt": 0o600, "tool": 0o750, "shared.txt": 0o664} {
		current, _ := stat(t, d, name)
		// The Mac's own copy says nothing about permissions it didn't change.
		saveWith(t, d, []byte("after, longer"), name, current.Version, fileInput{Executable: !runnable(mode)})
		if got := modeOf(t, filepath.Join(folder, name)); got != mode {
			t.Errorf("%s became %v, want %v", name, got, mode)
		}
		content, err := os.ReadFile(filepath.Join(folder, name))
		if err != nil || string(content) != "after, longer" {
			t.Errorf("%s holds %q, %v", name, content, err)
		}
	}
}

// macOS can send a change of permission on its own, and on a disk others use as it is nothing but
// a person's edit may change anything. So it's never sent, and the server's answer stands.
func TestAPermissionOnlyChangeIsNeverSentOverSFTP(t *testing.T) {
	folder := t.TempDir()
	file := filepath.Join(folder, "script.sh")
	if err := os.WriteFile(file, []byte("echo"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(file, 0o644); err != nil {
		t.Fatal(err)
	}
	d := openSFTP(t, startSFTP(t, folder))
	current, _ := stat(t, d, "script.sh")
	before := snapshotTree(t, folder)

	answer, err := d.setExecutable(context.Background(), "script.sh", current.Version, true)
	if err != nil {
		t.Fatal(err)
	}
	if answer.Executable {
		t.Error("the answer says the file can be run, which the server doesn't")
	}
	if after := snapshotTree(t, folder); !slices.Equal(before, after) {
		t.Errorf("the server changed:\nbefore %v\nafter  %v", before, after)
	}
}

// snapshotTree is everything about a folder that viewing it must leave as it was: every name,
// kind, permission, size, date, link target and byte, including anything the app would add.
func snapshotTree(t *testing.T, root string) []string {
	t.Helper()
	var lines []string
	err := filepath.WalkDir(root, func(p string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		info, err := os.Lstat(p)
		if err != nil {
			return err
		}
		relative, _ := filepath.Rel(root, p)
		line := fmt.Sprintf("%s %v %d %d", relative, info.Mode(), info.Size(), info.ModTime().UnixNano())
		switch {
		case info.Mode()&os.ModeSymlink != 0:
			target, err := os.Readlink(p)
			if err != nil {
				return err
			}
			line += " -> " + target
		case info.Mode().IsRegular():
			content, err := os.ReadFile(p)
			if err != nil {
				return err
			}
			digest := sha256.Sum256(content)
			line += " " + hex.EncodeToString(digest[:])
		}
		lines = append(lines, line)
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return lines
}

// A drive on a disk someone uses as it is: listing, opening and downloading change nothing at all,
// not even a permission, a date or a folder of the app's own.
func TestViewingAnSFTPDriveWritesNothing(t *testing.T) {
	folder := t.TempDir()
	app := filepath.Join(folder, "Tool.app", "Contents")
	for _, dir := range []string{filepath.Join(app, "MacOS"), filepath.Join(app, "Frameworks", "Kit.framework", "Versions", "A")} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	files := map[string]os.FileMode{
		filepath.Join(app, "Info.plist"):                                          0o644,
		filepath.Join(app, "MacOS", "Tool"):                                       0o755,
		filepath.Join(app, "Frameworks", "Kit.framework", "Versions", "A", "Kit"): 0o755,
		filepath.Join(folder, "private.txt"):                                      0o600,
	}
	for file, mode := range files {
		if err := os.WriteFile(file, []byte("bytes of "+filepath.Base(file)), mode); err != nil {
			t.Fatal(err)
		}
		if err := os.Chmod(file, mode); err != nil {
			t.Fatal(err)
		}
	}
	links := map[string]string{
		filepath.Join(app, "Frameworks", "Kit.framework", "Versions", "Current"): "A",
		filepath.Join(app, "Frameworks", "Kit.framework", "Kit"):                 "Versions/Current/Kit",
		filepath.Join(folder, "outside"):                                         "/etc",
	}
	for link, target := range links {
		if err := os.Symlink(target, link); err != nil {
			t.Fatal(err)
		}
	}
	// Old dates, so anything that touched a date shows.
	old := time.Date(2020, 1, 2, 3, 4, 5, 0, time.UTC)
	_ = filepath.WalkDir(folder, func(p string, entry fs.DirEntry, err error) error {
		if err == nil && entry.Type()&os.ModeSymlink == 0 {
			_ = os.Chtimes(p, old, old)
		}
		return nil
	})
	before := snapshotTree(t, folder)

	d := openSFTP(t, startSFTP(t, folder))
	ctx := context.Background()
	var counter atomic.Int64
	var walk func(dir string)
	walk = func(dir string) {
		items, err := d.list(ctx, dir)
		if err != nil {
			t.Fatalf("list %q: %v", dir, err)
		}
		for _, item := range items {
			if _, err := d.stat(ctx, item.Path); err != nil {
				t.Fatalf("stat %q: %v", item.Path, err)
			}
			if item.IsDirectory {
				walk(item.Path)
				continue
			}
			destination := filepath.Join(t.TempDir(), "copy")
			if err := d.download(ctx, item.Path, destination, &counter, ""); err != nil {
				t.Fatalf("download %q: %v", item.Path, err)
			}
		}
	}
	walk("")
	if err := d.health(ctx); err != nil {
		t.Fatal(err)
	}

	if after := snapshotTree(t, folder); !slices.Equal(before, after) {
		t.Errorf("viewing the drive changed the server:\nbefore %v\nafter  %v", before, after)
	}
	// The program inside the app is seen as runnable, and its plist isn't.
	program, _ := stat(t, d, "Tool.app/Contents/MacOS/Tool")
	plist, _ := stat(t, d, "Tool.app/Contents/Info.plist")
	if !program.Executable || plist.Executable {
		t.Errorf("program runnable %v, plist runnable %v", program.Executable, plist.Executable)
	}
}

// WebDAV keeps no permissions, so the file's details carry the one an app needs.
func TestAnExecutableKeepsItsBitOverWebDAV(t *testing.T) {
	for _, encrypted := range []bool{false, true} {
		t.Run(fmt.Sprintf("encrypted=%v", encrypted), func(t *testing.T) {
			d := openDetailsDrive(t, localDetailsServer(t), "a", encrypted)
			first := saveWith(t, d, []byte("program"), "tool", "", fileInput{Executable: true})
			if item, _ := stat(t, d, "tool"); !item.Executable {
				t.Fatal("a file saved as runnable isn't one")
			}
			if !first.Item.Executable {
				t.Error("the save's answer doesn't say the file can be run")
			}
			saveWith(t, d, []byte("program, edited"), "tool", first.Item.Version, fileInput{Executable: false})
			if item, _ := stat(t, d, "tool"); item.Executable {
				t.Error("an edit saved as not runnable is still listed as runnable")
			}
		})
	}
}

// A person's chmod on WebDAV goes into the file's details, and never touches the file.
func TestAChmodTravelsWithoutAnUpload(t *testing.T) {
	d := openDetailsDrive(t, localDetailsServer(t), "a", false)
	saved := saveWith(t, d, []byte("#!/bin/sh"), "script.sh", "", fileInput{Modified: ownModified})
	_, before := stat(t, d, "script.sh")

	changed, err := d.setExecutable(context.Background(), "script.sh", saved.Item.Version, true)
	if err != nil {
		t.Fatal(err)
	}
	item, after := stat(t, d, "script.sh")
	if !changed.Executable || !item.Executable {
		t.Errorf("answer runnable %v, listed runnable %v", changed.Executable, item.Executable)
	}
	if !unchanged(before, after) || item.Version != saved.Item.Version {
		t.Error("changing the permission changed the file")
	}
	if item.OwnModifiedNS != ownModified.UnixNano() || item.SHA256 != sum([]byte("#!/bin/sh")) {
		t.Error("the file's other details were lost")
	}

	// A version macOS doesn't have is a peer's save, and isn't described by what this Mac saw.
	if _, err := d.setExecutable(context.Background(), "script.sh", "not-this-version", false); !errors.Is(err, errPeerChanged) {
		t.Errorf("a stale base came back as %v", err)
	}
	back, err := d.setExecutable(context.Background(), "script.sh", item.Version, false)
	if err != nil || back.Executable {
		t.Errorf("clearing it gave %+v, %v", back, err)
	}
}

// Details from before this field read as they always did, and a file that can't be run is
// described in exactly the old words, so an older build sees nothing new.
func TestOldDetailsStillRead(t *testing.T) {
	d := openDetailsDrive(t, localDetailsServer(t), "a", false)
	saveWith(t, d, []byte("content"), "plain.txt", "", fileInput{Modified: ownModified, Created: ownCreated})
	item, entry := stat(t, d, "plain.txt")
	if strings.Contains(entry.Details, "executable") {
		t.Errorf("a file that can't be run says so in its details: %s", entry.Details)
	}
	if item.Executable || item.OwnModifiedNS != ownModified.UnixNano() || item.CreatedNS != ownCreated.UnixNano() {
		t.Errorf("old details read as %+v", item)
	}
}

// A link is kept as rclone keeps one, a small file holding its target, on every server.
func TestALinkIsStoredAsARcloneLink(t *testing.T) {
	servers := map[string]func(t *testing.T) *drive{
		"webdav": func(t *testing.T) *drive { return openDetailsDrive(t, localDetailsServer(t), "a", false) },
		"sftp":   func(t *testing.T) *drive { return openSFTP(t, startSFTP(t, t.TempDir())) },
		"sftp encrypted": func(t *testing.T) *drive {
			config := startSFTP(t, t.TempDir())
			config.Encrypted, config.VaultPassword, config.CreateVault = true, interopPassword, true
			return openSFTP(t, config)
		},
	}
	for name, open := range servers {
		t.Run(name, func(t *testing.T) {
			d := open(t)
			saveWith(t, d, []byte("Versions/Current/Kit"), "Kit.rclonelink", "", fileInput{})
			items, err := d.list(context.Background(), "")
			if err != nil {
				t.Fatal(err)
			}
			if len(items) != 1 || items[0].LinkTarget != "Versions/Current/Kit" {
				t.Fatalf("listed %+v", items)
			}
			if item, _ := stat(t, d, "Kit.rclonelink"); item.LinkTarget != "Versions/Current/Kit" {
				t.Errorf("stat gave target %q", item.LinkTarget)
			}
		})
	}
}

func TestABigRcloneLinkIsAPlainFile(t *testing.T) {
	d := openSFTP(t, startSFTP(t, t.TempDir()))
	saveWith(t, d, []byte(strings.Repeat("a", maxLinkBytes+1)), "big.rclonelink", "", fileInput{})
	saveWith(t, d, []byte("two\nlines"), "text.rclonelink", "", fileInput{})
	saveWith(t, d, []byte("nul\x00inside"), "binary.rclonelink", "", fileInput{})
	items, err := d.list(context.Background(), "")
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range items {
		if item.LinkTarget != "" {
			t.Errorf("%s was read as a link to %q", item.Path, item.LinkTarget)
		}
	}
}

// Both would land on one name on the disk, so the link shows as the file it really is.
func TestAFileWinsOverALinkOfTheSameName(t *testing.T) {
	d := openSFTP(t, startSFTP(t, t.TempDir()))
	saveWith(t, d, []byte("target"), "name.rclonelink", "", fileInput{})
	saveWith(t, d, []byte("a real file"), "name", "", fileInput{})
	items, err := d.list(context.Background(), "")
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range items {
		if item.LinkTarget != "" {
			t.Errorf("%s was read as a link beside a file of its name", item.Path)
		}
	}
	if item, _ := stat(t, d, "name.rclonelink"); item.LinkTarget != "" {
		t.Error("stat read it as a link beside a file of its name")
	}
}
