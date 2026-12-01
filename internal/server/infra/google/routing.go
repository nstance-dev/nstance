// Nstance <https://nstance.dev>
// Copyright The Nstance Authors
// SPDX-License-Identifier: Apache-2.0

package google

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"os/exec"
	"time"
)

// WaitForLeaderRoute waits for IPv4 replies to use the interface owning the
// leader address. An attached address alone does not mean DHCP and policy
// routing are ready. IPv6 routing is managed separately by the guest agent.
func WaitForLeaderRoute(ctx context.Context, address string) error {
	ip := net.ParseIP(address)
	if ip == nil {
		return fmt.Errorf("invalid leader IP %q", address)
	}
	if ip.To4() == nil {
		return nil
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	ticker := time.NewTicker(500 * time.Millisecond)
	defer ticker.Stop()
	for {
		err := checkLeaderRoute(ctx, ip)
		if err == nil {
			return nil
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("waiting for leader return route: %w (last check: %v)", ctx.Err(), err)
		case <-ticker.C:
		}
	}
}

// checkLeaderRoute asks the kernel which interface would carry a reply to a
// remote client. Route lookup sends no packets to the documentation address.
func checkLeaderRoute(ctx context.Context, ip net.IP) error {
	output, err := exec.CommandContext(ctx, "ip", "-j", "-4", "route", "get", "192.0.2.1", "from", ip.String()).CombinedOutput()
	if err != nil {
		return fmt.Errorf("lookup route: %w: %s", err, output)
	}
	var routes []struct {
		Dev     string `json:"dev"`
		Gateway string `json:"gateway"`
	}
	if err := json.Unmarshal(output, &routes); err != nil {
		return fmt.Errorf("decode route: %w", err)
	}
	if len(routes) != 1 || routes[0].Gateway == "" {
		return fmt.Errorf("leader has no gateway route")
	}
	iface, err := net.InterfaceByName(routes[0].Dev)
	if err != nil {
		return err
	}
	addresses, err := iface.Addrs()
	if err != nil {
		return err
	}
	for _, address := range addresses {
		if network, ok := address.(*net.IPNet); ok && network.IP.Equal(ip) {
			return nil
		}
	}
	return fmt.Errorf("reply would use %s, which does not own leader IP %s", iface.Name, ip)
}
