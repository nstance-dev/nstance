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

// EnsureLeaderRoute prepares and checks the return path for an IPv4 or IPv6
// leader address before leader services start. Attaching the NIC and assigning
// its address is not enough: replies must leave through that NIC, not the
// server's permanent interface. It waits for guest-managed policy routing and,
// for IPv6, adds the missing default route through the advertised router.
func EnsureLeaderRoute(ctx context.Context, address string) error {
	ip := net.ParseIP(address)
	if ip == nil {
		return fmt.Errorf("invalid leader IP %q", address)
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
		if ip.To4() == nil {
			if routeErr := addLeaderIPv6Default(ctx, ip); routeErr != nil {
				err = routeErr
			} else if err = checkLeaderRoute(ctx, ip); err == nil {
				return nil
			}
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("waiting for leader return route: %w (last check: %v)", ctx.Err(), err)
		case <-ticker.C:
		}
	}
}

// addLeaderIPv6Default installs a default route in the leader's routing table
// (102), using the router advertised on the NIC that owns the leader address.
// Google's advertisements identify the router but give it a zero default-router
// lifetime, so networkd cannot install this route, even with Gateway=_ipv6ra.
// The kernel removes the route when the leader NIC is detached.
func addLeaderIPv6Default(ctx context.Context, ip net.IP) error {
	output, err := exec.CommandContext(ctx, "ip", "-j", "-6", "route", "show", "table", "102", "proto", "ra").CombinedOutput()
	if err != nil {
		return fmt.Errorf("read leader router advertisements: %w: %s", err, output)
	}
	var routes []struct {
		Dev     string `json:"dev"`
		Gateway string `json:"gateway"`
	}
	if err := json.Unmarshal(output, &routes); err != nil {
		return fmt.Errorf("decode leader router advertisements: %w", err)
	}
	for _, route := range routes {
		if route.Gateway == "" {
			continue
		}
		iface, err := net.InterfaceByName(route.Dev)
		if err != nil {
			continue
		}
		addresses, err := iface.Addrs()
		if err != nil {
			return err
		}
		for _, address := range addresses {
			if network, ok := address.(*net.IPNet); ok && network.IP.Equal(ip) {
				output, err := exec.CommandContext(ctx, "ip", "-6", "route", "replace", "default", "via", route.Gateway, "dev", route.Dev, "table", "102").CombinedOutput()
				if err != nil {
					return fmt.Errorf("set leader default route: %w: %s", err, output)
				}
				return nil
			}
		}
	}
	return fmt.Errorf("waiting for router advertisement on leader interface")
}

// checkLeaderRoute asks the kernel which interface would carry a reply to a
// remote client. Route lookup sends no packets to the documentation address.
func checkLeaderRoute(ctx context.Context, ip net.IP) error {
	family, destination := "-4", "192.0.2.1"
	if ip.To4() == nil {
		family, destination = "-6", "2001:db8::1"
	}
	output, err := exec.CommandContext(ctx, "ip", "-j", family, "route", "get", destination, "from", ip.String()).CombinedOutput()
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
