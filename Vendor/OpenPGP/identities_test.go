package main

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/ProtonMail/go-crypto/openpgp/packet"
	openpgp "github.com/ProtonMail/go-crypto/openpgp/v2"
)

func runRequest(t *testing.T, req request) response {
	t.Helper()
	var out response
	if err := perform(req, &out); err != nil {
		t.Fatalf("%s: %v", req.Operation, err)
	}
	return out
}

func checkTrust(t *testing.T, home, want string) keyInfo {
	t.Helper()
	keys := runRequest(t, request{Operation: "list", Home: home}).Keys
	if len(keys) != 1 || keys[0].IdentityTrust != want {
		t.Fatalf("expected one %s key, got %+v", want, keys)
	}
	return keys[0]
}

func TestLocalOwnershipAndVerification(t *testing.T) {
	home, imported := t.TempDir(), t.TempDir()
	generated := runRequest(t, request{Operation: "generate", Home: home, Name: "Test", Email: "test@example.test", Password: "test password"})
	key := checkTrust(t, home, "own")
	ids := []string{generated.Fingerprint}
	set := request{Operation: "setVerification", Home: home, Fingerprints: ids, Identity: key.Identities[0].Value, Verified: new(true)}
	if err := perform(set, &response{}); operationErrorCode(err) != "verificationUnavailable" {
		t.Fatalf("changed a generated key: %v", err)
	}
	public := filepath.Join(home, "key.asc")
	runRequest(t, request{Operation: "export", Home: home, Fingerprints: ids, Output: public})
	reimport := request{Operation: "import", Home: home, Input: public}
	runRequest(t, reimport)
	checkTrust(t, home, "own")

	runRequest(t, request{Operation: "import", Home: imported, Input: filepath.Join(home, keyringName)})
	if !checkTrust(t, imported, "unverified").HasSecret {
		t.Fatal("private key not imported")
	}
	set.Home = imported
	for _, selection := range [][]string{nil, {key.KeyID}, {key.Fingerprint, key.Fingerprint}, {key.SubkeyIDs[0]}} {
		bad := set
		bad.Fingerprints = selection
		if err := perform(bad, &response{}); err == nil {
			t.Fatalf("accepted an invalid selection %v", selection)
		}
	}
	runRequest(t, set)
	reimport.Home = imported
	runRequest(t, reimport)
	checkTrust(t, imported, "verified")
	if err := deleteKeys(imported, []string{key.Fingerprint, "missing"}); err != errKeyNotFound {
		t.Fatalf("expected stale selection error, got %v", err)
	}
	checkTrust(t, imported, "verified")
	runRequest(t, request{Operation: "delete", Home: imported, Fingerprints: ids})
	runRequest(t, reimport)
	if checkTrust(t, imported, "unverified").HasSecret {
		t.Fatal("public export contained secret material")
	}
}

func TestGeneratedKeySurvivesUnavailableIdentityStore(t *testing.T) {
	home := t.TempDir()
	if err := os.Mkdir(filepath.Join(home, identitiesName), 0700); err != nil {
		t.Fatal(err)
	}
	generated := runRequest(t, request{Operation: "generate", Home: home, Name: "Test", Password: "test password"})
	key := checkTrust(t, home, "unverified")
	if !runRequest(t, request{Operation: "list", Home: home}).IdentityStorageUnavailable {
		t.Fatal("unreadable identity records should trigger a warning")
	}
	if key.Fingerprint != generated.Fingerprint || !key.HasSecret {
		t.Fatal("generated key was not saved")
	}
	if err := deleteKeys(home, []string{key.Fingerprint}); operationErrorCode(err) != "identityStorage" {
		t.Fatalf("deleted a key without clearing its local record: %v", err)
	}
	checkTrust(t, home, "unverified")
}

func TestVerificationMatchesCurrentPrimaryIdentity(t *testing.T) {
	home := t.TempDir()
	entity, err := openpgp.NewEntity("First", "", "", &packet.Config{
		Algorithm: packet.PubKeyAlgoEdDSA, Time: func() time.Time { return time.Now().Add(-time.Hour) },
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := updateKeys(home, entity); err != nil {
		t.Fatal(err)
	}
	set := request{Operation: "setVerification", Home: home, Fingerprints: []string{fingerprint(entity.PrimaryKey)}, Identity: "First", Verified: new(true)}
	runRequest(t, set)
	checkTrust(t, home, "verified")

	// An updated certificate with the same fingerprint but a new primary ID.
	delete(entity.Identities, "First")
	if err := entity.AddUserId("Second", "", "", nil); err != nil {
		t.Fatal(err)
	}
	if err := updateKeys(home, entity); err != nil {
		t.Fatal(err)
	}
	checkTrust(t, home, "unverified")
	if err := perform(set, &response{}); operationErrorCode(err) != "verificationUnavailable" {
		t.Fatalf("accepted stale identity: %v", err)
	}
	set.Identity = "Second"
	runRequest(t, set)
	if err := entity.Revoke(packet.KeyCompromised, "", nil); err != nil {
		t.Fatal(err)
	}
	if err := updateKeys(home, entity); err != nil {
		t.Fatal(err)
	}
	if key := checkTrust(t, home, "verified"); key.Validity != "revoked" {
		t.Fatalf("revocation lost: %+v", key)
	}
	set.Verified = new(false)
	runRequest(t, set)
	checkTrust(t, home, "unverified")
	set.Verified = new(true)
	if err := perform(set, &response{}); operationErrorCode(err) != "verificationUnavailable" {
		t.Fatalf("verified a revoked key: %v", err)
	}
}

func TestSignatureTrustUsesSigningSubkeysPrimaryIdentity(t *testing.T) {
	home := t.TempDir()
	config := &packet.Config{Algorithm: packet.PubKeyAlgoEdDSA}
	entity, err := openpgp.NewEntity("Signer", "", "", config)
	if err != nil {
		t.Fatal(err)
	}
	if err := entity.AddSigningSubkey(config); err != nil {
		t.Fatal(err)
	}
	if err := updateKeys(home, entity); err != nil {
		t.Fatal(err)
	}
	id := fingerprint(entity.PrimaryKey)
	subkey := fingerprint(entity.Subkeys[len(entity.Subkeys)-1].PublicKey)
	input, signature, encrypted := filepath.Join(home, "input"), filepath.Join(home, "sig"), filepath.Join(home, "encrypted")
	if err := os.WriteFile(input, []byte("signed data"), 0600); err != nil {
		t.Fatal(err)
	}
	sign := request{Operation: "protect", Home: home, SigningKey: id, Files: []string{input}, Output: signature}
	runRequest(t, sign)
	sign.Output, sign.Recipients = encrypted, []string{id}
	runRequest(t, sign)

	checkSignature := func(req request, status, trust string) {
		t.Helper()
		sigs := runRequest(t, req).Report.Signatures
		if len(sigs) != 1 || sigs[0].Fingerprint != subkey || sigs[0].Status != status || sigs[0].IdentityTrust != trust {
			t.Fatalf("expected %s signature, trust %q, got %+v", status, trust, sigs)
		}
		if status == "valid" && sigs[0].PrimaryFingerprint != id {
			t.Fatal("signature missing the primary fingerprint used for verification")
		}
	}
	verify := request{Operation: "verify", Home: home, Input: input, Signature: signature}
	decrypt := request{Operation: "decrypt", Home: home, Input: encrypted, Output: filepath.Join(home, "output")}
	checkSignature(verify, "valid", "unverified")
	set := request{Operation: "setVerification", Home: home, Fingerprints: []string{id}, Identity: "Signer", Verified: new(true)}
	runRequest(t, set)
	checkSignature(verify, "valid", "verified")
	checkSignature(decrypt, "valid", "verified")
	if err := os.WriteFile(input, []byte("modified"), 0600); err != nil {
		t.Fatal(err)
	}
	checkSignature(verify, "invalid", "")
	if err := os.WriteFile(input, []byte("signed data"), 0600); err != nil {
		t.Fatal(err)
	}
	verify.Home = t.TempDir()
	checkSignature(verify, "unknownSigner", "")
	verify.Home = home

	// A partially decodable record must not confer trust or prevent reading.
	if err := os.WriteFile(filepath.Join(home, identitiesName), []byte(`{"`+id+`":{"identity":"Signer","trust":"verified"},"bad":1}`), 0600); err != nil {
		t.Fatal(err)
	}
	checkTrust(t, home, "unverified")
	checkSignature(verify, "valid", "unverified")
	decrypt.Output = filepath.Join(home, "second-output")
	checkSignature(decrypt, "valid", "unverified")
	if err := perform(set, &response{}); operationErrorCode(err) != "identityStorage" {
		t.Fatalf("overwrote a corrupted record: %v", err)
	}
}
