package sync

import "time"

// Wire types for the generic local-first delta sync of notes and files.
//
// Deletes ride on the existing deleted_at soft-delete column: clients see and
// send an IsDeleted boolean, the server maps it to/from deleted_at. Timestamps
// are client-authored — Push writes UpdatedAt verbatim and resolves conflicts
// Last-Write-Wins (a row whose incoming UpdatedAt is not newer is skipped).

// SyncNote is a notes row on the wire (both directions).
type SyncNote struct {
	BaseUpdatedAt *time.Time `json:"baseUpdatedAt,omitempty"`
	ID            string     `json:"id"`
	Title         *string    `json:"title"`
	Content       string     `json:"content"`
	IsPinned      bool       `json:"isPinned"`
	// IsPublic gates the note's read-only web page (WAB-45). An older client
	// omits it, which decodes to false — the safe side: private.
	IsPublic  bool      `json:"isPublic"`
	IsDeleted bool      `json:"isDeleted"`
	CreatedAt time.Time `json:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt"`
}

// SyncFilePull is a files row sent to clients. URL/ThumbnailURL are the stable
// proxy URLs (never-expiring); clients download the bytes into their blob cache.
type SyncFilePull struct {
	ID           string    `json:"id"`
	Name         string    `json:"name"`
	MimeType     string    `json:"mimeType"`
	SizeBytes    int       `json:"sizeBytes"`
	URL          string    `json:"url"`
	ThumbnailURL *string   `json:"thumbnailUrl"`
	IsPinned     bool      `json:"isPinned"`
	IsDeleted    bool      `json:"isDeleted"`
	CreatedAt    time.Time `json:"createdAt"`
	UpdatedAt    time.Time `json:"updatedAt"`
}

// SyncFilePush is a files row authored by a client. Ext lets the server derive
// the canonical storage_key (files/{id}/original.{ext}); the raw bytes are
// uploaded separately (blobs-first) via PUT /api/sync/files/{id}/blob, which
// also generates the PDF thumbnail and is what sets HasThumbnail true here.
type SyncFilePush struct {
	ID           string    `json:"id"`
	Name         string    `json:"name"`
	Ext          string    `json:"ext"`
	MimeType     string    `json:"mimeType"`
	SizeBytes    int       `json:"sizeBytes"`
	HasThumbnail bool      `json:"hasThumbnail"`
	IsPinned     bool      `json:"isPinned"`
	IsDeleted    bool      `json:"isDeleted"`
	CreatedAt    time.Time `json:"createdAt"`
	UpdatedAt    time.Time `json:"updatedAt"`
}

// PullResponse returns every row changed since the client's cursor (including
// soft-deleted rows). ServerTime becomes the client's next cursor.
type PullResponse struct {
	Cursor     string         `json:"cursor"`
	ServerTime time.Time      `json:"serverTime"`
	Notes      []SyncNote     `json:"notes"`
	Files      []SyncFilePull `json:"files"`
}

// PushRequest is a batch of client-authored rows to upsert (LWW).
type PushRequest struct {
	ClientTime time.Time      `json:"clientTime"`
	Notes      []SyncNote     `json:"notes"`
	Files      []SyncFilePush `json:"files"`
}

// Applied counts rows that actually won LWW (incoming was newer).
type Applied struct {
	Notes int `json:"notes"`
	Files int `json:"files"`
}

type PushResponse struct {
	ServerTime time.Time `json:"serverTime"`
	Applied    Applied   `json:"applied"`
	// Canonical rows let a client reconcile a rejected edit immediately.
	Notes []SyncNote `json:"notes"`
}
