// Apache 2 license - developer@infinitecontext.com

package main

// Symbolic links. Neither server can hold a link this app could trust: WebDAV has none, and a real
// one on SFTP would let a write go wherever it points. So a link is a small file named
// `name.rclonelink` holding its target, as rclone's own --links stores one, and `rclone copy -l`
// turns it back into a link with no CloudAccess involved. On the server it's an ordinary file,
// so it goes through every save, claim, trash and conflict rule as one.
//
// Only reading recognises one. Nothing here ever creates a real link on a server, and real links
// already on an SFTP server stay out of every listing, as they always have.

import (
	"context"
	"fmt"
	"io"
	"path"
	"strings"
	"sync"
	"unicode/utf8"
)

const (
	// linkSuffix ends the name of a file that holds a link's target.
	linkSuffix = ".rclonelink"
	// maxLinkBytes is the longest target read. A bigger file is a file, whatever it's called.
	maxLinkBytes = 1024
	// linkTargetsKept bounds what's remembered of targets already read.
	linkTargetsKept = 4096
)

// linkTargets remembers targets by the version they were read from, so a listing reads each link
// once, not on every poll.
type linkTargets struct {
	mu   sync.Mutex
	read map[string]string
}

func (l *linkTargets) get(key string) (string, bool) {
	l.mu.Lock()
	defer l.mu.Unlock()
	target, ok := l.read[key]
	return target, ok
}

func (l *linkTargets) put(key, target string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.read == nil || len(l.read) >= linkTargetsKept {
		l.read = map[string]string{}
	}
	l.read[key] = target
}

// mayBeLink says whether an item is worth reading as a link.
func mayBeLink(item remoteItem) bool {
	name := path.Base(item.Path)
	return !item.IsDirectory && strings.HasSuffix(name, linkSuffix) && len(name) > len(linkSuffix) &&
		item.Size > 0 && item.Size <= maxLinkBytes
}

// validLinkTarget accepts only what a link could point at: text with no line breaks or NUL.
func validLinkTarget(content []byte) (string, bool) {
	if len(content) == 0 || len(content) > maxLinkBytes || !utf8.Valid(content) {
		return "", false
	}
	target := string(content)
	if strings.ContainsAny(target, "\x00\n\r") {
		return "", false
	}
	return target, true
}

// readLinkTarget reads the target a link's file holds, or nothing if it isn't one.
func (d *drive) readLinkTarget(ctx context.Context, item remoteItem) string {
	if !mayBeLink(item) {
		return ""
	}
	key := item.Path + "\x00" + item.Version + "\x00" + fmt.Sprint(item.Size)
	if item.Version != "" {
		if target, ok := d.links.get(key); ok {
			return target
		}
	}
	object, err := d.f.NewObject(ctx, item.Path)
	if err != nil {
		return ""
	}
	in, stop, err := openWithin(ctx, object)
	if err != nil {
		return ""
	}
	defer stop()
	defer in.Close()
	content, err := io.ReadAll(io.LimitReader(in, maxLinkBytes+1))
	if err != nil {
		return ""
	}
	target, ok := validLinkTarget(content)
	if !ok {
		return ""
	}
	if item.Version != "" {
		d.links.put(key, target)
	}
	return target
}

// withLinkTargets fills in the targets of the links in a listing. A file of the link's own name
// wins: the two would land on one name on the disk, so the link shows as the file it really is.
func (d *drive) withLinkTargets(ctx context.Context, items []remoteItem) {
	names := make(map[string]bool, len(items))
	for _, item := range items {
		names[path.Base(item.Path)] = true
	}
	for i := range items {
		if !mayBeLink(items[i]) || names[strings.TrimSuffix(path.Base(items[i].Path), linkSuffix)] {
			continue
		}
		items[i].LinkTarget = d.readLinkTarget(ctx, items[i])
	}
}

// withLinkTarget fills in one item's target, looking for a file of the link's own name first.
func (d *drive) withLinkTarget(ctx context.Context, item *remoteItem) {
	if !mayBeLink(*item) {
		return
	}
	if _, found, err := d.exists(ctx, strings.TrimSuffix(item.Path, linkSuffix)); err != nil || found {
		return
	}
	item.LinkTarget = d.readLinkTarget(ctx, *item)
}
