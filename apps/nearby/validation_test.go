package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestManifestLimits(t *testing.T) {
	id := digest(nil)
	file := Entry{Path: "folder", Hash: id}
	child := Entry{Path: "Folder/item", Hash: id}
	for _, files := range [][]Entry{
		{file, child}, {child, file}, {child, child},
		{{Path: "file. ", Hash: id}},
		{{Path: "a\nb", Hash: id}},
		{{Path: "dir./item", Hash: id}},
	} {
		if _, err := (Offer{ID: id, Files: files}).validate(); err == nil {
			t.Errorf("accepted invalid manifest %v", files)
		}
	}
	valid := Offer{ID: id, Files: []Entry{child, {Path: "Folder", Directory: true}, {Path: "Folder.txt", Hash: id}}}
	if _, err := valid.validate(); err != nil {
		t.Fatal(err)
	}
	o := Offer{ID: id}
	for i := 0; i < 32; i++ {
		o.Files = append(o.Files, Entry{Path: strings.Repeat("a", i+1), Hash: id, Size: 1 << 50})
	}
	if _, err := o.validate(); err != nil {
		t.Fatal(err)
	}
	o.Files = append(o.Files, Entry{Path: "extra", Hash: id, Size: 1})
	if _, err := o.validate(); err == nil {
		t.Fatal("accepted over-limit final entry")
	}
}

func TestRePairRequiresReceiptApproval(t *testing.T) {
	sender := testNode(t, t.TempDir(), nil)
	asked := false
	receiver := testNode(t, t.TempDir(), func(ev Event) {
		if ev.Type == "ask" && strings.HasPrefix(ev.Text, "Receive ") {
			asked = true
		}
	})
	job, err := prepare([]string{t.TempDir()}, Peer{ID: receiver.id})
	if err != nil {
		t.Fatal(err)
	}
	receipt := filepath.Join(receiver.dir, receiptID(sender.id, job.Offer)+".receipt")
	peer := Peer{ID: sender.id}
	receiver.remember(peer)
	approval := filepath.Join(receiver.dir, receiptID(sender.id, job.Offer)+".grant")
	if err := store(approval, sender.id); err != nil {
		t.Fatal(err)
	}
	receiver.command(Command{Op: "forget", ID: sender.id})
	receiver.remember(peer)
	// A legacy receipt does not carry the identity needed for revocation.
	if err := store(receipt, "accepted"); err != nil {
		t.Fatal(err)
	}
	if err := exchange(t, sender, receiver, job, false); err != nil {
		t.Fatal(err)
	}
	if !asked {
		t.Fatal("re-pair reused previous acceptance")
	}
}

func TestSharedVectors(t *testing.T) {
	if syncFolder(strings.Repeat("a", 64), strings.Repeat("b", 64)) != "Lightspeed-Sync-fa0dafbf43f1f551" {
		t.Fatal("sync destination changed")
	}
	var v struct {
		Sender, Receipt string
		Offer           Offer
		Paths           map[string]bool
		Codes           map[uint32]string
	}
	data, err := os.ReadFile("../../tests/vectors/core.json")
	if err != nil {
		t.Fatal(err)
	}
	if err = json.Unmarshal(data, &v); err != nil {
		t.Fatal(err)
	}
	if n, err := v.Offer.validate(); err != nil || n != 7 || receiptID(v.Sender, v.Offer) != v.Receipt {
		t.Fatal("receipt mismatch", err)
	}
	for p, ok := range v.Paths {
		if portablePath(p) != ok {
			t.Errorf("path %q", p)
		}
	}
	for n, code := range v.Codes {
		if approvalCode(n) != code {
			t.Errorf("code %d", n)
		}
	}
}

// Existing grants and partial files are addressed by the Go JSON digest.
func TestLegacyReceiptEncoding(t *testing.T) {
	sender := digest([]byte("sender"))
	for _, sync := range []string{"", digest([]byte("rule"))} {
		o := Offer{Sync: sync, ID: digest(nil), Files: []Entry{
			{Path: "旅行", Directory: true},
			{Path: "旅行/a<&>\u2028\u2029\".jpg", Hash: digest(nil), Size: 1 << 40},
		}}
		encoded, err := json.Marshal(o)
		if err != nil {
			t.Fatal(err)
		}
		if receiptID(sender, o) != digest(append([]byte(sender), encoded...)) {
			t.Fatal("receipt key changed")
		}
	}
}
