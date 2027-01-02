package main

import (
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	openpgp "github.com/ProtonMail/go-crypto/openpgp/v2"
)

const identitiesName = "identities.json"

// Only the exact primary user ID and full primary fingerprint are verified.
// Never infer ownership from a private key present in an imported certificate.
type identityRecord struct {
	Identity string `json:"identity"`
	Trust    string `json:"trust"`
}

type identityRecords map[string]identityRecord

func (records identityRecords) trust(id string, primary *openpgp.Identity) string {
	if record, ok := records[id]; ok && primary != nil && primary.Name == record.Identity {
		return record.Trust
	}
	return "unverified"
}

func loadIdentities(home string) (identityRecords, error) {
	file, err := openRegular(filepath.Join(home, identitiesName))
	if errors.Is(err, os.ErrNotExist) {
		return make(identityRecords), nil
	}
	if err != nil {
		return nil, errIdentityStorage
	}
	defer file.Close()
	data, err := io.ReadAll(file)
	var records identityRecords
	if err != nil || json.Unmarshal(data, &records) != nil || records == nil {
		return nil, errIdentityStorage
	}
	for _, record := range records {
		if record.Identity == "" || (record.Trust != "own" && record.Trust != "verified") {
			return nil, errIdentityStorage
		}
	}
	return records, nil
}

func (records identityRecords) save(home string) error {
	if err := writeKeyringFile(home, identitiesName, func(output io.Writer) error {
		return json.NewEncoder(output).Encode(records)
	}); err != nil {
		return errIdentityStorage
	}
	return nil
}

func storeGeneratedKey(home string, entity *openpgp.Entity) error {
	return editKeyring(home, func(keys openpgp.EntityList) error {
		if err := saveKeys(home, append(keys, entity)); err != nil {
			return err
		}
		// The key is already safely stored. If ownership cannot be recorded,
		// report successful generation and leave it unverified in the list.
		_, primary := entity.PrimaryIdentity(time.Now(), nil)
		if records, err := loadIdentities(home); err == nil && primary != nil {
			records[fingerprint(entity.PrimaryKey)] = identityRecord{primary.Name, "own"}
			_ = records.save(home)
		}
		return nil
	})
}

func forgetIdentities(home string, ids []string) error {
	records, err := loadIdentities(home)
	if err != nil {
		return err
	}
	before := len(records)
	for _, id := range ids {
		delete(records, strings.ToUpper(id))
	}
	if len(records) == before {
		return nil
	}
	return records.save(home)
}

func setVerification(req request) error {
	if len(req.Fingerprints) != 1 || req.Verified == nil {
		return errVerificationUnavailable
	}
	return editKeyring(req.Home, func(keys openpgp.EntityList) error {
		key := findKey(keys, req.Fingerprints[0])
		if key == nil {
			return errKeyNotFound
		}
		now := time.Now()
		_, primary := key.PrimaryIdentity(now, nil)
		if primary == nil || primary.Name == "" || primary.Name != req.Identity {
			return errVerificationUnavailable
		}
		records, err := loadIdentities(req.Home)
		if err != nil {
			return err
		}
		id := fingerprint(key.PrimaryKey)
		trust := records.trust(id, primary)
		if *req.Verified {
			if _, err := key.VerifyPrimaryKey(now, nil); err != nil || trust == "own" {
				return errVerificationUnavailable
			}
			records[id] = identityRecord{primary.Name, "verified"}
		} else {
			if trust != "verified" {
				return errVerificationUnavailable
			}
			delete(records, id)
		}
		return records.save(req.Home)
	})
}
