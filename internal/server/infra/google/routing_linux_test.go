// Nstance <https://nstance.dev>
// Copyright The Nstance Authors
// SPDX-License-Identifier: Apache-2.0

package google

import (
	"context"
	"os"
	"os/exec"
	"testing"
	"time"
)

// TestLeaderRoute checks real kernel route selection in a disposable namespace.
// Run as root with iproute2, unshare and CAP_NET_ADMIN to exercise it.
func TestLeaderRoute(t *testing.T) {
	if os.Getenv("NSTANCE_ROUTING_TEST_NAMESPACE") != "1" {
		if os.Geteuid() != 0 {
			t.Skip("requires root and a private network namespace")
		}
		for _, tool := range []string{"ip", "unshare"} {
			if _, err := exec.LookPath(tool); err != nil {
				t.Skipf("requires %s", tool)
			}
		}
		if err := exec.Command("unshare", "--net", "true").Run(); err != nil {
			t.Skipf("network namespaces unavailable: %v", err)
		}
		executable, err := os.Executable()
		if err != nil {
			t.Fatal(err)
		}
		cmd := exec.Command("unshare", "--net", executable, "-test.run=^TestLeaderRoute$", "-test.v")
		cmd.Env = append(os.Environ(), "NSTANCE_ROUTING_TEST_NAMESPACE=1")
		if output, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("isolated routing test: %v\n%s", err, output)
		}
		return
	}
	command := func(args ...string) {
		t.Helper()
		if output, err := exec.Command("ip", args...).CombinedOutput(); err != nil {
			t.Fatalf("ip %v: %v\n%s", args, err, output)
		}
	}
	wait := func(address string, wantReady bool) {
		t.Helper()
		timeout := 100 * time.Millisecond
		if wantReady {
			timeout = 2 * time.Second
		}
		ctx, cancel := context.WithTimeout(context.Background(), timeout)
		defer cancel()
		err := EnsureLeaderRoute(ctx, address)
		if (err == nil) != wantReady {
			t.Fatalf("EnsureLeaderRoute(%s) = %v; want ready=%t", address, err, wantReady)
		}
	}
	command("link", "add", "permanent", "type", "dummy")
	command("link", "set", "permanent", "up")
	command("addr", "add", "10.1.0.2/24", "dev", "permanent")
	command("route", "add", "default", "via", "10.1.0.1", "dev", "permanent")
	for range 2 {
		command("link", "add", "leader", "type", "dummy")
		command("link", "set", "leader", "up")
		command("addr", "add", "10.2.0.7/32", "dev", "leader")
		wait("10.2.0.7", false) // Bindable, but replies would leave on permanent.
		command("route", "add", "table", "102", "default", "via", "10.2.0.1", "dev", "leader", "onlink")
		wait("10.2.0.7", false) // A table alone does not select the return path.
		command("rule", "add", "priority", "102", "from", "10.2.0.7/32", "table", "102")
		wait("10.2.0.7", true)
		wait("10.1.0.2", true) // Permanent-NIC traffic still uses its own gateway.
		command("route", "del", "table", "102", "default")
		command("route", "add", "table", "102", "10.2.0.0/24", "dev", "leader")
		wait("10.2.0.7", false) // Google DHCP supplies subnet routes, not a default.
		command("rule", "del", "priority", "102", "from", "10.2.0.7/32", "table", "102")
		command("link", "del", "leader")
		wait("10.2.0.7", false)
	}
	command("-6", "addr", "add", "2001:db8:1::2/64", "dev", "permanent", "nodad")
	command("-6", "route", "add", "default", "via", "2001:db8:1::1", "dev", "permanent")
	for range 2 {
		command("link", "add", "leader", "type", "dummy")
		command("link", "set", "leader", "up")
		command("-6", "addr", "add", "fd00::7/128", "dev", "leader", "nodad")
		wait("fd00::7", false)
		command("-6", "route", "add", "table", "102", "default", "via", "fe80::1", "dev", "leader", "onlink")
		wait("fd00::7", false)
		command("-6", "rule", "add", "priority", "102", "from", "fd00::7/128", "table", "102")
		wait("fd00::7", true)
		wait("2001:db8:1::2", true)
		command("-6", "route", "del", "table", "102", "default")
		command("-6", "route", "add", "table", "102", "fd00::/64", "dev", "leader")
		wait("fd00::7", false)
		command("-6", "route", "replace", "table", "102", "fd00::/64", "via", "fe80::1", "dev", "leader", "proto", "ra", "onlink")
		wait("fd00::7", true) // The advertised router supplies the missing default.
		command("-6", "rule", "del", "priority", "102", "from", "fd00::7/128", "table", "102")
		command("link", "del", "leader")
		wait("fd00::7", false)
	}
	wait("not-an-ip", false)
}
