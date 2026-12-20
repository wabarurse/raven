package shared

import "testing"

func setRequiredEnv(t *testing.T) {
	t.Helper()
	for k, v := range map[string]string{
		"DATABASE_URL":  "postgres://u:p@localhost:5432/db",
		"S3_ENDPOINT":   "http://localhost:9000",
		"S3_ACCESS_KEY": "k",
		"S3_SECRET_KEY": "s",
		"S3_BUCKET":     "b",
		"IS_DEV":        "",
		"PORT":          "",
	} {
		t.Setenv(k, v)
	}
	for _, k := range []string{"PUBLIC_ADDR", "PRIVATE_ADDR", "API_PUBLIC_BASE_URL", "API_PRIVATE_BASE_URL", "KEEP_PUBLIC_API"} {
		t.Setenv(k, "")
	}
}

func TestConfigDefaultsToTheSingleListener(t *testing.T) {
	setRequiredEnv(t)
	cfg, err := LoadConfig()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.PublicAddr != ":8080" || cfg.PrivateAddr != "" {
		t.Fatalf("addrs = %q / %q, want :8080 and no private door", cfg.PublicAddr, cfg.PrivateAddr)
	}
	if cfg.APIPrivateBaseURL != cfg.APIPublicBaseURL {
		t.Fatalf("private base = %q, want the public one %q", cfg.APIPrivateBaseURL, cfg.APIPublicBaseURL)
	}
}

func TestConfigSplitsTheDoors(t *testing.T) {
	setRequiredEnv(t)
	t.Setenv("PUBLIC_ADDR", ":8080")
	t.Setenv("PRIVATE_ADDR", ":8081")
	t.Setenv("API_PUBLIC_BASE_URL", "https://notes.example")
	t.Setenv("API_PRIVATE_BASE_URL", "https://host.tailnet.ts.net:8443")
	cfg, err := LoadConfig()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.PublicAddr != ":8080" || cfg.PrivateAddr != ":8081" {
		t.Fatalf("addrs = %q / %q", cfg.PublicAddr, cfg.PrivateAddr)
	}
	if cfg.APIPublicBaseURL != "https://notes.example" || cfg.APIPrivateBaseURL != "https://host.tailnet.ts.net:8443" {
		t.Fatalf("bases = %q / %q", cfg.APIPublicBaseURL, cfg.APIPrivateBaseURL)
	}
}

func TestConfigRejectsTheSameAddrForBothDoors(t *testing.T) {
	setRequiredEnv(t)
	t.Setenv("PUBLIC_ADDR", ":8080")
	t.Setenv("PRIVATE_ADDR", ":8080")
	if _, err := LoadConfig(); err == nil {
		t.Fatal("two doors on one port must be a config error")
	}
}

func TestConfigKeepPublicAPIIsOffUnlessTrue(t *testing.T) {
	setRequiredEnv(t)
	if cfg, err := LoadConfig(); err != nil || cfg.KeepPublicAPI {
		t.Fatalf("unset KEEP_PUBLIC_API: keep = %v, err = %v", cfg != nil && cfg.KeepPublicAPI, err)
	}
	for v, want := range map[string]bool{"true": true, "TRUE": true, "false": false, "1": false} {
		t.Setenv("KEEP_PUBLIC_API", v)
		cfg, err := LoadConfig()
		if err != nil || cfg.KeepPublicAPI != want {
			t.Errorf("KEEP_PUBLIC_API=%q: keep = %v, want %v (err %v)", v, cfg != nil && cfg.KeepPublicAPI, want, err)
		}
	}
}
